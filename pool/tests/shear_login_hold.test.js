// A login that comes while the pool is checking a block its Sentinel node has already named.
//
// The pool is then behind its node for the seconds the check takes and may give no job. A
// miner told `pool_syncing` dials again only after five seconds (sheark-miner/quill/pool.js,
// RETRY_MS, the same in every published miner), so the job on the new block would reach it up to
// five seconds late. Such a login is held instead and answered with the job of the NEW block as
// soon as the pool is level again:
//   - only while the pool is behind its node with that node linked; any other cause is told
//     `pool_syncing` at once, as before;
//   - for LOGIN_HOLD_MS at most, which leaves the miner's own wait for the answer (DIAL_MS)
//     five seconds to spare; then `pool_syncing` (its miner dials again five seconds later and
//     goes on with the job it has, if it has one);
//   - a held login is a connection not logged in: it has the places of those and no more, takes
//     no logged-in miner's place while it is held, and one that hangs up frees its place at once;
//   - many held at once are answered a few at a time, so that answering them is no standstill;
//   - if the node's link goes while a login is held, it is told `pool_syncing` at once;
//   - one that sends anything while it is held is hung up on;
//   - the rules by address hold for it as for any connection not logged in: on a full port it
//     gives way to a newcomer as they do (the youngest of a network block that holds more than
//     its share at once; after PENDING_KEEP_MS the oldest of the address with the most; a proven
//     address's first two never), and one whose address is refused meanwhile is given no job;
//   - a pool that is stopped lets them all go.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { devNode } from '../../crypto/qr/dev_kit.js';
import { SHARE_WIRE } from '../src/shear_fair.js';

const SIG = Buffer.from([0x0d, 0x0a, 0x0d, 0x0a, 0x00, 0x0d, 0x0a, 0x51, 0x55, 0x49, 0x54, 0x0a]);
function v2(ip) {
  const body = Buffer.concat([Buffer.from(ip.split('.').map(Number)), Buffer.from([127, 0, 0, 1]), Buffer.from([0x9c, 0x40, 0x04, 0x57])]);
  return Buffer.concat([SIG, Buffer.from([0x21, 0x11, 0x00, body.length]), body]);
}
const pause = (ms) => new Promise((r) => setTimeout(r, ms));
async function until(check, what, ms = 8_000) {
  const end = Date.now() + ms;
  while (!check()) {
    if (Date.now() > end) throw new Error(`not ${what}`);
    await pause(5);
  }
}
// A connection that logs in and does not wait for the answer. ip: the address a front names
// for it (a port behind the front), or null.
// halfOpen: it does not hang up when the pool does (a miner that does not close its side).
async function conn(port, worker, ip = null, { halfOpen = false } = {}) {
  const sock = net.connect({ host: '127.0.0.1', port, allowHalfOpen: halfOpen });
  const s = { sock, lines: [], closed: false, buf: '', at: null };
  sock.on('data', (chunk) => {
    s.buf += chunk.toString('latin1');
    for (let nl = s.buf.indexOf('\n'); nl >= 0; nl = s.buf.indexOf('\n')) {
      s.lines.push(JSON.parse(s.buf.slice(0, nl)));
      if (s.at === null) s.at = performance.now();
      s.buf = s.buf.slice(nl + 1);
    }
  });
  sock.on('close', () => { s.closed = true; });
  // (A connection the system refuses fails its case: it does not wait for ever.)
  await new Promise((r, no) => {
    sock.once('connect', r);
    sock.once('error', no);
  });
  sock.on('error', () => {});
  if (ip !== null) sock.write(v2(ip));
  sock.write(`${JSON.stringify({ worker })}\n`);
  return s;
}
// A job cache whose job names the tip the test says: what the port's clock makes, and what a
// login is given.
function tips() {
  const state = { tip: 'aa', ticks: 0 };
  let made = null;
  const make = () => ({ ok: true, job: { prev: state.tip }, template: null, block: null, figures: null });
  return {
    state,
    jobs: {
      tick() {
        state.ticks += 1;
        made = make();
        return made;
      },
      current: () => made ?? { ok: false, reason: 'no_job' },
    },
  };
}
const SYNCING = { ok: false, reason: 'pool_syncing' };

test('a login that comes while the pool is behind its linked node is held, and given the job of the new block when the pool is level again', async () => {
  const { startStratum, LOGIN_HOLD_MS } = await import('../src/shear_login.js');
  const miner = await import('../../sheark-miner/quill/pool.js');
  // The miner waits DIAL_MS in all for the answer to its login, from the moment it dials.
  assert.deepEqual([miner.DIAL_MS, miner.RETRY_MS, LOGIN_HOLD_MS], [20_000, 5_000, 15_000]);
  assert.ok(LOGIN_HOLD_MS + 5_000 <= miner.DIAL_MS, 'the hold leaves the miner\'s own wait five seconds');
  const { node } = devNode();
  const { state, jobs } = tips();
  let may = true;
  let late = false;
  const stratum = await startStratum({ node, jobs, ready: () => may, behind: () => late });
  const open = [];
  try {
    await until(() => state.ticks >= 1, 'the first job made');
    const first = await conn(stratum.port, 'rig');
    open.push(first);
    await until(() => first.lines.length === 1, 'given a job');
    assert.equal(first.lines[0].job.prev, 'aa');
    // The node names a new block: the pool is behind it while it checks.
    may = false;
    late = true;
    const held = await conn(stratum.port, 'rig');
    open.push(held);
    await until(() => stratum.held === 1, 'held');
    await pause(400);
    assert.deepEqual([held.lines, held.closed, stratum.held], [[], false, 1], 'held without a word');
    // The check ends: the tip is the new block's.
    state.tip = 'bb';
    may = true;
    late = false;
    const from = performance.now();
    await until(() => held.lines.length === 1, 'answered');
    assert.ok(held.at - from < 1_000, `answered ${Math.round(held.at - from)} ms after the pool was level`);
    assert.deepEqual([held.lines[0].ok, held.lines[0].job.prev, held.closed, stratum.held], [true, 'bb', false, 0]);
  } finally {
    for (const s of open) s.sock.destroy();
    await stratum.close();
  }
});

test('a login while the pool may give no work for another cause is told pool_syncing at once, as before', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  // No node linked (behind() false), and a port that is not told what "behind" is.
  for (const more of [{ behind: () => false }, {}]) {
    const stratum = await startStratum({ node, jobs: tips().jobs, ready: () => false, ...more });
    try {
      const from = performance.now();
      const s = await conn(stratum.port, 'rig');
      await until(() => s.closed, 'hung up on');
      assert.deepEqual([s.lines, stratum.held], [[SYNCING], 0]);
      assert.ok(s.at - from < 2_000);
    } finally {
      await stratum.close();
    }
  }
});

test('a held login is told pool_syncing when its time is over, and at once when the node\'s link goes', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  let late = true;
  assert.throws(() => startStratum({ node, holdMs: -1 }), /pool_room/);
  assert.throws(() => startStratum({ node, behind: 1 }), /pool_hold/);
  const stratum = await startStratum({ node, jobs: tips().jobs, ready: () => false, behind: () => late, holdMs: 600 });
  try {
    const from = performance.now();
    const s = await conn(stratum.port, 'rig');
    await until(() => s.closed, 'hung up on');
    assert.deepEqual(s.lines, [SYNCING]);
    assert.ok(s.at - from >= 590 && s.at - from < 3_000, `told after ${Math.round(s.at - from)} ms`);
    assert.equal(stratum.held, 0);
  } finally {
    await stratum.close();
  }
  // The link goes: told at once, long before its time would be over (a minute here).
  const long = await startStratum({ node, jobs: tips().jobs, ready: () => false, behind: () => late, holdMs: 60_000 });
  try {
    const t = await conn(long.port, 'rig');
    await until(() => long.held === 1, 'held');
    const went = performance.now();
    late = false;
    await until(() => t.closed, 'hung up on');
    assert.deepEqual([t.lines, long.held], [[SYNCING], 0]);
    assert.ok(t.at - went < 5_000, `told ${Math.round(t.at - went)} ms after the link went`);
  } finally {
    await long.close();
  }
});

test('a held login that sends anything is hung up on and given no job; one that hangs up frees its place at once', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  let may = false;
  // The pool's counts: a worker is counted from the job it is given.
  const counted = [];
  const stats = { login: (worker) => { counted.push(worker); return { share() {}, close() {} }; } };
  const stratum = await startStratum({ node, jobs: tips().jobs, stats, ready: () => may, behind: () => !may });
  // (Every connection of this case is closed at its end, however it ends: one that does not
  // hang up by itself would keep a failed run from ending.)
  const open = [];
  try {
    // One that does not close its side when the pool hangs up: the pool holds its connection
    // for HANG_MS more, and it is held for no job in that time.
    const deaf = await conn(stratum.port, 'deaf', null, { halfOpen: true });
    open.push(deaf);
    await until(() => stratum.held === 1, 'held');
    deaf.sock.write(Buffer.alloc(64, 0x01));
    let ended = false;
    deaf.sock.once('end', () => { ended = true; });
    await until(() => ended, 'hung up on');
    may = true;
    await pause(200);
    assert.deepEqual([deaf.lines, counted, stratum.held], [[], [], 0], 'one hung up on while held is given no job and not counted');
    deaf.sock.destroy();
    may = false;
    const talker = await conn(stratum.port, 'rig');
    const quiet = await conn(stratum.port, 'rig');
    open.push(talker, quiet);
    await until(() => stratum.held === 2, 'both held');
    assert.equal(stratum.room().live, 2);
    talker.sock.write(Buffer.alloc(64, 0x01));
    await until(() => talker.closed, 'hung up on');
    assert.deepEqual([talker.lines, stratum.held], [[], 1]);
    quiet.sock.destroy();
    await until(() => stratum.held === 0 && stratum.room().live === 0, 'its place freed');
    // And one whose login line had more behind it is not held at all.
    const sock = net.connect({ host: '127.0.0.1', port: stratum.port });
    const lines = [];
    let shut = false;
    sock.on('data', (c) => lines.push(c.toString('latin1')));
    sock.on('close', () => { shut = true; });
    await new Promise((r, no) => {
      sock.once('connect', r);
      sock.once('error', no);
    });
    sock.on('error', () => {});
    sock.write(`${JSON.stringify({ worker: 'rig' })}\nmore`);
    try {
      await until(() => shut, 'hung up on');
    } finally {
      sock.destroy();
    }
    assert.deepEqual([lines.join(''), stratum.held], [`${JSON.stringify(SYNCING)}\n`, 0]);
    may = true;
    await pause(200);
    assert.deepEqual([talker.lines, counted], [[], []]);
  } finally {
    for (const s of open) s.sock.destroy();
    await stratum.close();
  }
});

test('on a full port held logins have the places of connections not logged in and no more, and no miner that is logged in goes for them', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  let may = true;
  const { state, jobs } = tips();
  const stratum = await startStratum({ node, jobs, ready: () => may, behind: () => !may, proxy: 'v2', maxSockets: 8, pendingKeepMs: 60_000 });
  const open = [];
  try {
    assert.equal(stratum.pendingRoom, 1);
    await until(() => state.ticks >= 1, 'the first job made');
    const miners = [];
    for (let i = 0; i < 8; i += 1) miners.push(await conn(stratum.port, `rig${i}`, `10.${i}.0.1`));
    open.push(...miners);
    await until(() => miners.every((m) => m.lines.length === 1), 'all given a job');
    assert.ok(miners.every((m) => m.lines[0].ok === true && !m.closed), 'eight miners logged in');
    may = false;
    const late = [];
    for (let i = 0; i < 24; i += 1) late.push(await conn(stratum.port, `late${i}`, `10.${100 + i}.0.1`));
    open.push(...late);
    await pause(400);
    // Past its room the port takes pendingRoom connections not logged in, and one more that a
    // newcomer of another network block may take the place of.
    const seen = `held ${stratum.held}, live ${stratum.room().live}, miners gone ${miners.filter((m) => m.closed).length}, late gone ${late.filter((m) => m.closed).length}, late told ${late.filter((m) => m.lines.length > 0).length}`;
    assert.ok(stratum.held >= 1 && stratum.held <= stratum.pendingRoom + 1, seen);
    assert.ok(stratum.room().live <= 8 + stratum.pendingRoom + 1, `live ${stratum.room().live}`);
    assert.deepEqual(miners.map((m) => [m.closed, m.lines.length]), miners.map(() => [false, 1]), 'every miner still has its place');
    assert.ok(late.every((s) => s.lines.length === 0), 'none of them told anything yet');
    const before = stratum.held;
    const mine = late.filter((s) => !s.closed);
    assert.equal(mine.length, before);
    mine[0].sock.destroy();
    await until(() => stratum.held === before - 1, 'the place of one that hung up');
  } finally {
    for (const s of open) s.sock.destroy();
    await stratum.close();
  }
});

test('held logins answered on a full port take their seats as any login does: a rig\'s own old seat goes for its next login, one seat more for a new miner, and the port holds no more than its places', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  let may = true;
  const { state, jobs } = tips();
  const stratum = await startStratum({ node, jobs, ready: () => may, behind: () => !may, proxy: 'v2', maxSockets: 8, pendingRoom: 2, pendingKeepMs: 60_000 });
  const open = [];
  try {
    await until(() => state.ticks >= 1, 'the first job made');
    const miners = [];
    for (let i = 0; i < 8; i += 1) {
      miners.push(await conn(stratum.port, `rig${i}`, `10.${i}.0.1`));
      open.push(miners[i]);
    }
    await until(() => miners.every((m) => m.lines.length === 1), 'all given a job');
    may = false;
    // The first rig dials again, its old seat still open; and a miner the port has not seen.
    const again = await conn(stratum.port, 'rig0', '10.0.0.1');
    open.push(again);
    await until(() => stratum.held === 1, 'the rig held');
    const fresh = await conn(stratum.port, 'fresh', '10.100.0.1');
    open.push(fresh);
    await until(() => stratum.held === 2, 'both held');
    assert.deepEqual([stratum.room().live, miners.filter((m) => m.closed).length], [10, 0]);
    state.tip = 'bb';
    may = true;
    await until(() => [again, fresh].every((s) => s.lines.length === 1), 'both answered');
    await until(() => miners.filter((m) => m.closed).length >= 2, 'two seats given up');
    assert.deepEqual([again, fresh].map((s) => [s.lines[0].ok, s.lines[0].job.prev, s.closed]), [[true, 'bb', false], [true, 'bb', false]]);
    assert.equal(miners[0].closed, true, 'the rig\'s own old seat');
    assert.deepEqual([miners.filter((m) => m.closed).length, stratum.room().live, stratum.held], [2, 8, 0]);
  } finally {
    for (const s of open) s.sock.destroy();
    await stratum.close();
  }
});

test('eight hundred held logins are all answered, each with the new block\'s job', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const { state, jobs } = tips();
  let may = false;
  // (A longer hold than the pool's: a host slow to connect them all still holds every one.)
  const stratum = await startStratum({ node, jobs, ready: () => may, behind: () => !may, holdMs: 120_000, proxy: 'v2', maxSockets: 1_024 });
  const open = [];
  let clock = null;
  try {
    for (let i = 0; i < 800; i += 1) open.push(await conn(stratum.port, `rig${i}`, `10.${1 + (i >> 8)}.${i & 255}.1`));
    await until(() => stratum.held === 800, 'all held');
    // How long the thread stood still: the longest time between two turns of a 2 ms clock. A
    // note only: it counts the host's own stalls too, and 800 plain answers take less time
    // together than a stall does (the next case shows the slices).
    let last = performance.now();
    let still = 0;
    clock = setInterval(() => {
      const now = performance.now();
      still = Math.max(still, now - last);
      last = now;
    }, 2);
    await pause(50);
    still = 0;
    state.tip = 'cc';
    may = true;
    const from = performance.now();
    await until(() => open.every((s) => s.lines.length === 1), 'all answered', 20_000);
    const took = performance.now() - from;
    clearInterval(clock);
    console.log(`NOTE held logins answered: 800 in ${Math.round(took)} ms, the thread stood still ${Math.round(still)} ms at most`);
    assert.ok(open.every((s) => s.lines[0].ok === true && s.lines[0].job.prev === 'cc'));
    assert.equal(stratum.held, 0);
    assert.ok(took < 5_000, `answering took ${Math.round(took)} ms`);
  } finally {
    // (A clock left running would keep a failed run from ending.)
    clearInterval(clock);
    for (const s of open) s.sock.destroy();
    await stratum.close();
  }
});

test('held logins whose answers are slow to make are answered a slice at a time, a few in each turn of the thread', async () => {
  const { startStratum, HOLD_SLICE_MS } = await import('../src/shear_login.js');
  const { node } = devNode();
  const { state, jobs } = tips();
  // A fee desk that takes a millisecond of the thread to open a job's fee. It counts how many
  // it opens in one turn of the thread: a slice ends after HOLD_SLICE_MS, so one turn opens
  // nine at most however slow the host is (a stall of the host only makes them fewer).
  let opened = 0;
  let inTurn = 0;
  let mostInTurn = 0;
  let turning = true;
  const nextTurn = () => {
    inTurn = 0;
    if (turning) setImmediate(nextTurn);
  };
  const fee = {
    open() {
      opened += 1;
      inTurn += 1;
      mostInTurn = Math.max(mostInTurn, inTurn);
      const from = performance.now();
      while (performance.now() - from < 1) { /* the thread is busy */ }
      return { ok: true, feeBps: 0, poolCommitment: Buffer.alloc(48) };
    },
    drop() {},
  };
  let may = false;
  const stratum = await startStratum({ node, jobs, fee, ready: () => may, behind: () => !may, proxy: 'v2', maxSockets: 1_024 });
  const open = [];
  let clock = null;
  try {
    for (let i = 0; i < 300; i += 1) open.push(await conn(stratum.port, `rig${i}`, `10.${1 + (i >> 8)}.${i & 255}.1`));
    await until(() => stratum.held === 300, 'all held');
    assert.equal(opened, 0, 'no fee is opened while a login is held');
    let last = performance.now();
    let still = 0;
    clock = setInterval(() => {
      const now = performance.now();
      still = Math.max(still, now - last);
      last = now;
    }, 2);
    await pause(50);
    still = 0;
    setImmediate(nextTurn);
    state.tip = 'dd';
    may = true;
    await until(() => open.every((s) => s.lines.length === 1), 'all answered', 20_000);
    clearInterval(clock);
    console.log(`NOTE slow answers (1 ms each, a stand-in fee desk): 300 held logins, ${mostInTurn} at most in one turn of the thread, which stood still ${Math.round(still)} ms at most`);
    assert.equal(opened, 300);
    assert.ok(open.every((s) => s.lines[0].ok === true && s.lines[0].job.prev === 'dd'));
    // All at once they would be 300 in one turn. (Two slices' worth is asked: the first slice
    // of a clock's turn and the next may fall into one turn of this count.)
    assert.equal(HOLD_SLICE_MS, 8);
    assert.ok(mostInTurn >= 1 && mostInTurn <= 18, `${mostInTurn} held logins were answered in one turn of the thread`);
  } finally {
    // (A clock left running would keep a failed run from ending.)
    clearInterval(clock);
    turning = false;
    for (const s of open) s.sock.destroy();
    await stratum.close();
  }
});

// A fee desk that takes a millisecond of the thread to open a job's fee, so a slice answers nine
// held logins at most, as above. first(): run as it opens the first.
function slowDesk(first) {
  const desk = {
    opened: 0,
    open() {
      desk.opened += 1;
      if (desk.opened === 1) first();
      const from = performance.now();
      while (performance.now() - from < 1) { /* the thread is busy */ }
      return { ok: true, feeBps: 0, poolCommitment: Buffer.alloc(48) };
    },
    drop() {},
  };
  return desk;
}

test('when the tip moves again between two slices, the held logins not answered yet are given the newer tip\'s job; where the pool is behind its node again they are held on until it is level', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  for (const behindAgain of [false, true]) {
    const { state, jobs } = tips();
    let may = false;
    const desk = slowDesk(() => {
      if (behindAgain) may = false;
      else state.tip = 'hh';
    });
    const stratum = await startStratum({ node, jobs, fee: desk, ready: () => may, behind: () => !may, holdMs: 120_000 });
    const open = [];
    try {
      for (let i = 0; i < 40; i += 1) open.push(await conn(stratum.port, `rig${i}`));
      await until(() => stratum.held === 40, 'all held');
      state.tip = 'gg';
      may = true;
      if (behindAgain) {
        await until(() => desk.opened >= 1 && open.filter((s) => s.lines.length === 1).length === desk.opened, 'the first slice answered');
        assert.deepEqual([stratum.held, open.filter((s) => s.closed).length], [40 - desk.opened, 0], 'the rest held on');
        state.tip = 'hh';
        may = true;
      }
      await until(() => open.every((s) => s.lines.length === 1), 'all answered', 20_000);
      const told = open.map((s) => s.lines[0].job?.prev);
      const early = told.filter((tip) => tip === 'gg').length;
      assert.ok(early >= 1 && early <= 9, `${early} of 40 were given the job of the tip before`);
      assert.equal(told.filter((tip) => tip === 'hh').length, 40 - early);
      assert.deepEqual([desk.opened, stratum.held], [40, 0]);
    } finally {
      for (const s of open) s.sock.destroy();
      await stratum.close();
    }
  }
});

test('a pool that is stopped between two slices answers no held login after that, and lets them all go', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  let may = false;
  let ended = null;
  let atStop = null;
  // (The stop is set before the slice sets its next one, so it comes between the two.)
  const desk = slowDesk(() => setImmediate(() => {
    atStop = desk.opened;
    ended = stratum.close();
  }));
  const stratum = await startStratum({ node, jobs: tips().jobs, fee: desk, ready: () => may, behind: () => !may, holdMs: 120_000 });
  const open = [];
  try {
    for (let i = 0; i < 40; i += 1) open.push(await conn(stratum.port, `rig${i}`));
    await until(() => stratum.held === 40, 'all held');
    may = true;
    await until(() => ended !== null, 'stopped');
    await ended;
    await until(() => open.every((s) => s.closed), 'let go');
    assert.ok(atStop >= 1 && atStop <= 9, `${atStop} answered before the stop`);
    assert.deepEqual([desk.opened, stratum.held], [atStop, 0], 'none answered after it');
    assert.ok(open.filter((s) => s.lines.length > 0).length <= atStop);
  } finally {
    for (const s of open) s.sock.destroy();
    await stratum.close();
  }
});

// Three miners logged in on a port of six places, then the pool behind its node.
async function halfFull(more = {}) {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const { state, jobs } = tips();
  const net6 = { may: true };
  const stratum = await startStratum({ node, jobs, ready: () => net6.may, behind: () => !net6.may, proxy: 'v2', maxSockets: 6, ...more });
  const miners = [];
  try {
    await until(() => state.ticks >= 1, 'the first job made');
    for (let i = 0; i < 3; i += 1) miners.push(await conn(stratum.port, `rig${i}`, `10.${i + 1}.0.1`));
    await until(() => miners.every((m) => m.lines.length === 1), 'all given a job');
  } catch (err) {
    for (const m of miners) m.sock.destroy();
    await stratum.close();
    throw err;
  }
  return { stratum, miners, state, flag: net6 };
}
const X = '10.50.0.1';
const Y = '10.60.0.1';
const Z = '10.70.0.1';

test('on a full port a held login gives way at once only as a connection not logged in does: the youngest of a network block that holds more than its share, to a newcomer of another block', async () => {
  const { stratum, miners, state, flag } = await halfFull({ pendingKeepMs: 60_000 });
  const open = [...miners];
  try {
    assert.equal(stratum.pendingRoom, 0);
    flag.may = false;
    const xs = [];
    for (let i = 0; i < 3; i += 1) {
      xs.push(await conn(stratum.port, `x${i}`, X));
      await until(() => stratum.held === i + 1, 'held');
    }
    open.push(...xs);
    assert.equal(stratum.room().live, 6);
    // One more of the same address: the port is full and none gives way to it.
    const x4 = await conn(stratum.port, 'x3', X);
    open.push(x4);
    await until(() => x4.closed, 'refused');
    assert.deepEqual([x4.lines, stratum.held, xs.map((s) => s.closed)], [[], 3, [false, false, false]]);
    // One of another network block: the youngest of the block with more than its share goes.
    const y = await conn(stratum.port, 'y0', Y);
    open.push(y);
    await until(() => xs[2].closed, 'the youngest of the block gone');
    await until(() => stratum.held === 3, 'the newcomer held');
    assert.deepEqual([xs.map((s) => [s.closed, s.lines.length]), y.closed, y.lines], [[[false, 0], [false, 0], [true, 0]], false, []]);
    assert.ok(miners.every((m) => !m.closed), 'no miner that is logged in went');
    // Level again: those still held have the new block's job, and every miner its place.
    state.tip = 'ee';
    flag.may = true;
    await until(() => [xs[0], xs[1], y].every((s) => s.lines.length === 1), 'answered');
    assert.deepEqual([xs[0], xs[1], y].map((s) => [s.lines[0].ok, s.lines[0].job.prev, s.closed]), [[true, 'ee', false], [true, 'ee', false], [true, 'ee', false]]);
    assert.deepEqual([miners.map((m) => m.closed), stratum.held, stratum.room().live], [[false, false, false], 0, 6]);
  } finally {
    for (const s of open) s.sock.destroy();
    await stratum.close();
  }
});

test('a held login that has waited PENDING_KEEP_MS gives way to a newcomer on a full port: the oldest of the address with the most', async () => {
  const { stratum, miners, flag } = await halfFull({ pendingKeepMs: 200 });
  const open = [...miners];
  try {
    flag.may = false;
    const x1 = await conn(stratum.port, 'x0', X);
    await until(() => stratum.held === 1, 'held');
    const x2 = await conn(stratum.port, 'x1', X);
    await until(() => stratum.held === 2, 'held');
    const y = await conn(stratum.port, 'y0', Y);
    await until(() => stratum.held === 3, 'held');
    open.push(x1, x2, y);
    await pause(300);
    const z = await conn(stratum.port, 'z0', Z);
    open.push(z);
    await until(() => x1.closed, 'the oldest of the address with the most gone');
    await until(() => stratum.held === 3, 'the newcomer held');
    assert.deepEqual([x1.lines, x2.closed, y.closed, z.closed, z.lines], [[], false, false, false, []]);
    assert.ok(miners.every((m) => !m.closed), 'no miner that is logged in went');
  } finally {
    for (const s of open) s.sock.destroy();
    await stratum.close();
  }
});

test('the first two held logins of a proven address do not give way, and a held login of an address refused meanwhile is given no job', async () => {
  // Every share is taken: the address of the first miner is proven by one.
  const proven = await halfFull({ pendingKeepMs: 200, admit: () => ({ ok: true }) });
  const open = [...proven.miners];
  try {
    const { stratum, miners, flag } = proven;
    miners[0].sock.write(Buffer.alloc(SHARE_WIRE, 0x01));
    await until(() => miners[0].lines.length === 2, 'its share answered');
    assert.equal(miners[0].lines[1].ok, true);
    flag.may = false;
    const a2 = await conn(stratum.port, 'rig0', '10.1.0.1');
    await until(() => stratum.held === 1, 'held');
    const a3 = await conn(stratum.port, 'rig0', '10.1.0.1');
    await until(() => stratum.held === 2, 'held');
    const y = await conn(stratum.port, 'y0', Y);
    await until(() => stratum.held === 3, 'held');
    open.push(a2, a3, y);
    await pause(300);
    const z = await conn(stratum.port, 'z0', Z);
    open.push(z);
    // The proven address holds the most of them, and it is the other that goes.
    await until(() => y.closed, 'the one of the address that is not proven gone');
    await until(() => stratum.held === 3, 'the newcomer held');
    assert.deepEqual([y.lines, a2.closed, a3.closed, z.closed], [[], false, false, false]);
  } finally {
    for (const s of open) s.sock.destroy();
    await proven.stratum.close();
  }
  // A share that fails its work refuses its address (here at the first): its login that is
  // held is given no job when the pool is level, and another address's is.
  const bad = await halfFull({ workStrikes: 1, admit: () => ({ ok: false, reason: 'share_work' }) });
  const all = [...bad.miners];
  try {
    const { stratum, miners, state, flag } = bad;
    flag.may = false;
    const mine = await conn(stratum.port, 'rig0', '10.1.0.1');
    await until(() => stratum.held === 1, 'held');
    const other = await conn(stratum.port, 'y0', Y);
    await until(() => stratum.held === 2, 'held');
    all.push(mine, other);
    miners[0].sock.write(Buffer.alloc(SHARE_WIRE, 0x01));
    await until(() => miners[0].closed, 'hung up on for its share');
    assert.deepEqual(miners[0].lines[1], { ok: false, reason: 'share_work' });
    assert.deepEqual([mine.closed, mine.lines, stratum.held], [false, [], 2], 'held on while the pool is behind');
    state.tip = 'ff';
    flag.may = true;
    await until(() => mine.closed && other.lines.length === 1, 'the refused one let go, the other answered');
    assert.deepEqual([mine.lines, other.lines[0].ok, other.lines[0].job.prev, other.closed, stratum.held], [[], true, 'ff', false, 0]);
  } finally {
    for (const s of all) s.sock.destroy();
    await bad.stratum.close();
  }
});

test('a pool that is stopped while logins are held lets them go and ends', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const stratum = await startStratum({ node, jobs: tips().jobs, ready: () => false, behind: () => true });
  const a = await conn(stratum.port, 'rig');
  const b = await conn(stratum.port, 'rig');
  try {
    await until(() => stratum.held === 2, 'both held');
    const from = performance.now();
    await stratum.close();
    await until(() => a.closed && b.closed, 'let go');
    assert.ok(performance.now() - from < 3_000);
    assert.deepEqual([a.lines, b.lines, stratum.held], [[], [], 0]);
  } finally {
    a.sock.destroy();
    b.sock.destroy();
    await stratum.close();
  }
});
