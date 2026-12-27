// The miner port's checking time (shear_fair.js CheckTurns; Owner ruling C-1244 card P1, the
// peer layer's model of C-874/C-894). The port has one budget for the shares it checks: twice
// the honest share rate at 230 ms a check, less the time the pool's node spent on its
// peers' checks. Connections with a share waiting take turns, each the same part of it a
// round; a new connection starts owing the dearest check of late, so coming again buys no
// check; one whose answers are not read, or that made as many attempts in the last second as
// the cap allows, is passed over and keeps its place; and with the budget spent no one is
// checked until it comes back. No one is hung up for any of it.
import test from 'node:test';
import assert from 'node:assert/strict';

const fair = await import('../src/shear_fair.js');

function clock() {
  const c = { t: 0, peer: 0 };
  return { c, now: () => c.t, peerMs: () => c.peer };
}
function rig(opts = {}) {
  const { c, now, peerMs } = clock();
  const turns = new fair.CheckTurns({ now, peerMs, ...opts });
  const named = (name) => {
    const t = turns.join();
    t.name = name;
    return t;
  };
  // One check of `ms`: the clock moves on by it, as the thread did.
  const checkOne = (ms, more = () => true) => {
    const got = turns.next();
    if (!got.turn) return got;
    c.t += ms;
    turns.charge(got.turn, ms, more(got.turn));
    return got;
  };
  return { c, turns, named, checkOne };
}

test('the port\'s checking time is twice the honest share rate at 230 ms a check (Owner ruling C-1244 card P1)', () => {
  assert.equal(typeof fair.CheckTurns, 'function', 'CheckTurns');
  const honest = (2 * 128 * 1000) / 90_000;
  assert.equal(fair.SHARE_CHECK_MS, 230);
  assert.equal(fair.PORT_CHECK_MS_PER_SEC, Math.ceil(honest * 230));
  assert.equal(fair.PORT_CHECK_MS_PER_SEC, 655);
  assert.ok(fair.PORT_CHECK_BURST_MS >= fair.PORT_CHECK_MS_PER_SEC);
  assert.equal(fair.CHECK_COST_WINDOW_MS, 60_000);
});

test('connections with a share waiting take turns, one check each a round', () => {
  assert.equal(typeof fair.CheckTurns, 'function', 'CheckTurns');
  const { turns, named, checkOne } = rig();
  const all = ['a', 'b', 'c'].map(named);
  for (const t of all) turns.want(t);
  const order = [];
  for (let i = 0; i < 9; i++) order.push(checkOne(10).turn.name);
  assert.deepEqual(order, ['a', 'b', 'c', 'a', 'b', 'c', 'a', 'b', 'c']);
});

test('a new connection starts owing the dearest check of late: it waits a round more than one that stayed', () => {
  assert.equal(typeof fair.CheckTurns, 'function', 'CheckTurns');
  const { turns, named, checkOne } = rig();
  const a = named('a');
  const b = named('b');
  const stayed = named('stayed');
  turns.want(a);
  turns.want(b);
  turns.want(stayed);
  // A few rounds at 100 ms a check; `stayed` sends one and is idle after.
  for (let i = 0; i < 6; i++) checkOne(100, (t) => t !== stayed);
  turns.want(stayed);
  const fresh = named('fresh');
  turns.want(fresh);
  const order = [];
  for (let i = 0; i < 6; i++) order.push(checkOne(100, (t) => t === a || t === b).turn.name);
  // `stayed` is checked at its first turn; `fresh` is passed over once, so between the two
  // every other connection with a share waiting is checked: a round more.
  assert.ok(order.indexOf('stayed') < order.indexOf('fresh'), order.join(' '));
  const between = order.slice(order.indexOf('stayed') + 1, order.indexOf('fresh'));
  assert.ok(between.includes('a') && between.includes('b'), order.join(' '));
});

test('with the budget spent no one is checked until it comes back, and the node\'s peer time is taken out of it', () => {
  assert.equal(typeof fair.CheckTurns, 'function', 'CheckTurns');
  const { c, turns, named, checkOne } = rig();
  const a = named('a');
  turns.want(a);
  let spent = 0;
  while (turns.next().turn) {
    checkOne(240);
    spent += 240;
    assert.ok(spent < 10_000, 'the budget ends');
  }
  const held = turns.next();
  assert.equal(held.turn, undefined);
  assert.ok(held.waitMs > 0 && Number.isFinite(held.waitMs), `wait ${held.waitMs}`);
  // A second comes back as PORT_CHECK_MS_PER_SEC of time, less the node's peer time; and with
  // the peers having taken all of it, the miners still have their half (card R4-3).
  c.t += 1000;
  c.peer += fair.PORT_CHECK_MS_PER_SEC;
  assert.equal(turns.next().turn, a);
});

test('one whose answers are not read is passed over and keeps its place; so is one at the cap of attempts in the last second', () => {
  assert.equal(typeof fair.CheckTurns, 'function', 'CheckTurns');
  const { c, turns, named, checkOne } = rig();
  const deaf = named('deaf');
  const b = named('b');
  turns.want(deaf);
  turns.want(b);
  turns.hold(deaf, true);
  const order = [];
  for (let i = 0; i < 3; i++) order.push(checkOne(1).turn.name);
  assert.deepEqual(order, ['b', 'b', 'b']);
  turns.hold(deaf, false);
  assert.equal(checkOne(1).turn.name, 'deaf');
  // The cap is over any second: SHARES_PER_SECOND checks of no time, then none until the
  // first of them is a second old.
  const { turns: t2, named: n2, checkOne: one2, c: c2 } = rig();
  const fast = n2('fast');
  t2.want(fast);
  for (let i = 0; i < fair.SHARES_PER_SECOND; i++) {
    c2.t += 10;
    assert.equal(one2(0).turn, fast, `attempt ${i + 1}`);
  }
  const wait = t2.next();
  assert.equal(wait.turn, undefined);
  assert.ok(wait.waitMs > 0 && wait.waitMs <= 1000, `wait ${wait.waitMs}`);
  c2.t += wait.waitMs;
  assert.equal(t2.next().turn, fast);
  void c;
});

test('one that leaves is no longer given a turn', () => {
  assert.equal(typeof fair.CheckTurns, 'function', 'CheckTurns');
  const { turns, named, checkOne } = rig();
  const a = named('a');
  const b = named('b');
  turns.want(a);
  turns.want(b);
  turns.leave(a);
  const order = [];
  for (let i = 0; i < 3; i++) order.push(checkOne(5).turn.name);
  assert.deepEqual(order, ['b', 'b', 'b']);
});

test('the node\'s peer time while no one waits leaves no debt past one burst', () => {
  const { c, turns, named } = rig();
  // Ten minutes in which the node spent all of every second on its peers, and no share waited.
  c.t += 600_000;
  c.peer += 600_000;
  const a = named('a');
  turns.want(a);
  const got = turns.next();
  assert.ok(got.turn || got.waitMs <= Math.ceil((fair.PORT_CHECK_BURST_MS * 1000) / fair.PORT_CHECK_MS_PER_SEC), `waitMs ${got.waitMs}`);
});

test('turns are taken by address: the connections of one address share its turn (Owner ruling C-1244 card Q1)', () => {
  const { c, turns, checkOne } = rig();
  // 64 connections of one address, each with shares waiting that cost a full check.
  const many = Array.from({ length: 64 }, (_, i) => Object.assign(turns.join('v4:192.0.2.7'), { name: `x${i}` }));
  for (const t of many) turns.want(t);
  for (let i = 0; i < 10; i++) checkOne(230);
  // An honest miner of another address comes with one share.
  const start = c.t;
  const honest = Object.assign(turns.join('v4:198.51.100.9'), { name: 'honest' });
  turns.want(honest);
  const order = [];
  for (let i = 0; i < 6; i++) {
    const got = checkOne(230, (t) => t !== honest);
    if (got.turn) order.push(got.turn.name);
    else c.t += got.waitMs ?? 0;
  }
  assert.ok(order.indexOf('honest') >= 0 && order.indexOf('honest') <= 3, order.join(' '));
  assert.ok(c.t - start < 5_000, `checked after ${c.t - start} ms`);
  // Inside the address, its connections take turns.
  const xs = order.filter((n) => n !== 'honest');
  assert.equal(new Set(xs).size, xs.length, xs.join(' '));
});

test('a connection of an address that already has one owes nothing new; a new address owes the dearest check', () => {
  // The same rounds twice: once a's miner opens a second connection, once a new address
  // comes in its place. The second connection is checked sooner than the new address is.
  const at = (second) => {
    const { turns, checkOne } = rig();
    const a = Object.assign(turns.join('v4:192.0.2.1'), { name: 'a' });
    const b = Object.assign(turns.join('v4:192.0.2.2'), { name: 'b' });
    turns.want(a);
    turns.want(b);
    for (let i = 0; i < 4; i++) checkOne(200, (t) => t !== a || i < 2);
    const x = Object.assign(turns.join(second ? 'v4:192.0.2.1' : 'v4:192.0.2.9'), { name: 'x' });
    turns.want(x);
    const order = [];
    for (let i = 0; i < 6; i++) {
      const got = checkOne(200, (t) => t === b);
      if (got.turn) order.push(got.turn.name);
    }
    return order.indexOf('x');
  };
  const second = at(true);
  const fresh = at(false);
  assert.ok(second >= 0 && fresh >= 0, `${second} ${fresh}`);
  assert.ok(second < fresh, `second connection at ${second}, new address at ${fresh}`);
});

test('an address banks no credit from checks that cost nothing: it is at most one quantum ahead', () => {
  const { c, turns, checkOne } = rig();
  const at = (key) => {
    const t = turns.join(key);
    t.name = key;
    return t;
  };
  // A check of 100 ms sets the quantum.
  const first = at('v4:192.0.2.9');
  turns.want(first);
  checkOne(100, () => false);
  turns.leave(first);
  // Two addresses send frames refused before any hash, round after round: each is passed over
  // at its attempt cap while the other is checked.
  const a = at('v4:192.0.2.1');
  const c2 = at('v4:192.0.2.3');
  for (let round = 0; round < 6; round++) {
    turns.want(a);
    turns.want(c2);
    for (;;) {
      const got = checkOne(0);
      if (!got.turn) break;
    }
    c.t += 1000;
  }
  const b = at('v4:192.0.2.2');
  turns.want(b);
  let ahead = 0;
  for (;;) {
    const got = checkOne(100);
    assert.ok(got.turn, 'someone is checked');
    if (got.turn.name === 'v4:192.0.2.2') break;
    ahead += 1;
  }
  // Each of the two is at most one quantum ahead, and b, new, owes one: two checks each.
  assert.ok(ahead <= 4, `the two are checked ${ahead} times before b`);
});

test('the port keeps at least half its checking time for its miners, whatever its node\'s peers take (Owner card R4-3)', () => {
  assert.equal(fair.PORT_MINER_MS_PER_SEC, Math.ceil(fair.PORT_CHECK_MS_PER_SEC / 2));
  assert.equal(fair.PORT_MINER_MS_PER_SEC, 328);
  const { c, turns, named, checkOne } = rig();
  const a = named('a');
  turns.want(a);
  // The burst in hand first.
  while (turns.next().turn) checkOne(100);
  // A minute in which the node's peers take far more than the port's whole budget.
  const from = c.t;
  let checked = 0;
  while (c.t - from < 60_000) {
    c.peer += 5_000;
    const got = checkOne(100);
    if (got.turn) checked += 100;
    else c.t += got.waitMs ?? 10;
  }
  const secs = (c.t - from) / 1000;
  assert.ok(checked >= fair.PORT_MINER_MS_PER_SEC * secs - 200, `${checked} ms in ${secs} s`);
  assert.ok(checked <= fair.PORT_CHECK_MS_PER_SEC * secs + fair.PORT_CHECK_BURST_MS, `${checked} ms in ${secs} s`);
});

test('peer time that comes in a lump is taken out over the next intervals, not only the part one interval allows (round 5)', () => {
  const { c, turns, named, checkOne } = rig();
  const a = named('a');
  turns.want(a);
  while (turns.next().turn) checkOne(100);
  // A minute in which the node's peers take 300 ms once a second, in one lump.
  const from = c.t;
  let checked = 0;
  let second = from;
  while (c.t - from < 60_000) {
    if (c.t - second >= 1000) {
      c.peer += 300;
      second += 1000;
    }
    const got = checkOne(100);
    if (got.turn) checked += 100;
    else c.t += got.waitMs ?? 10;
  }
  const secs = (c.t - from) / 1000;
  // The port has its budget less the peers' 300 ms a second, give or take a burst.
  assert.ok(checked <= (fair.PORT_CHECK_MS_PER_SEC - 300) * secs + fair.PORT_CHECK_BURST_MS + 100, `${checked} ms in ${secs} s`);
  assert.ok(checked >= (fair.PORT_CHECK_MS_PER_SEC - 300) * secs - fair.PORT_CHECK_BURST_MS - 100, `${checked} ms in ${secs} s`);
});

test('the miners keep their half when the peers\' time comes in lumps far past the budget (round 5)', () => {
  const { c, turns, named, checkOne } = rig();
  const a = named('a');
  turns.want(a);
  while (turns.next().turn) checkOne(100);
  const from = c.t;
  let checked = 0;
  let second = from;
  while (c.t - from < 60_000) {
    if (c.t - second >= 1000) {
      c.peer += 20_000;
      second += 1000;
    }
    const got = checkOne(100);
    if (got.turn) checked += 100;
    else c.t += got.waitMs ?? 10;
  }
  const secs = (c.t - from) / 1000;
  assert.ok(checked >= fair.PORT_MINER_MS_PER_SEC * secs - 200, `${checked} ms in ${secs} s`);
});

test('the time taken out is all the thread spent on other than the port\'s own checks: its peers\' answers too (round 5)', async () => {
  // The turns count the time their checks took.
  const { turns, named, checkOne } = rig();
  const a = named('a');
  turns.want(a);
  checkOne(40);
  checkOne(60);
  assert.equal(turns.checkedMs, 100);
  // The thread's other time: its busy time less those checks, from when it is first read (the
  // thread's time before that is no peer time; round 6), never going back.
  assert.equal(typeof fair.otherThreadMs, 'function');
  let busy = 500;
  const other = fair.otherThreadMs(() => busy, turns);
  assert.equal(other(), 0);
  busy = 900;
  assert.equal(other(), 400);
  busy = 850;
  assert.equal(other(), 400, 'never less than before');
  // The thread's busy time is the event loop's own count.
  assert.equal(typeof fair.threadBusyMs, 'function');
  // (The loop counts a piece of work when the turn it ran in is over: read from a turn of the
  // loop's own, before the work, and again some turns after it.)
  await new Promise((r) => setTimeout(r, 2));
  const one = fair.threadBusyMs();
  await new Promise((r) => setImmediate(() => {
    const end = performance.now() + 30;
    while (performance.now() < end);
    r();
  }));
  await new Promise((r) => setTimeout(r, 5));
  assert.ok(fair.threadBusyMs() - one >= 25, `${fair.threadBusyMs() - one} ms`);
  // The pool's port takes it so: the boot gives the port the thread's busy time.
  const { readFileSync } = await import('node:fs');
  const boot = readFileSync(new URL('../src/shear_boot.js', import.meta.url), 'utf8');
  assert.match(boot, /busyMs: threadBusyMs/);
});

test('one look ahead looks at 64 turns at most, those passed over counted', () => {
  // 200 connections wait, by turns in groups of their own, in one group's blocks, and in one
  // address: the turn being checked, and the first `skip` of the others, are of no use.
  for (const [shape, join] of [
    ['a group each', (turns, i) => turns.join(`g${i}`)],
    ['one group, a block each', (turns, i) => turns.join('U', `a${i}`, `b${i}`)],
    ['one address', (turns) => turns.join('g')],
  ]) {
    for (const skip of [200, 64, 63, 61, 0]) {
      const { turns } = rig();
      const all = Array.from({ length: 200 }, (_, i) => join(turns, i));
      const me = turns.join('me');
      for (const t of all) turns.want(t);
      turns.want(me);
      let looked = 0;
      const got = turns.upcoming(me, 3, (t) => {
        looked += 1;
        return all.indexOf(t) < skip;
      });
      // (One turn of each address is given, so of one address one at most.)
      const want = all.slice(skip, 64).slice(0, shape === 'one address' ? 1 : 3);
      assert.deepEqual(got.map((t) => all.indexOf(t)), want.map((t) => all.indexOf(t)), `${shape}, ${skip} passed over`);
      assert.equal(looked, Math.min(64, skip + want.length), `${shape}, ${skip} passed over: turns looked at`);
    }
  }
  // One that cannot be checked now (its answers not read) is looked at as any.
  const { turns } = rig();
  const all = Array.from({ length: 65 }, (_, i) => turns.join(`g${i}`));
  const me = turns.join('me');
  for (const t of all) turns.want(t);
  for (const t of all.slice(0, 63)) turns.hold(t, true);
  assert.deepEqual(turns.upcoming(me, 3), [all[63]]);
  turns.hold(all[63], true);
  assert.deepEqual(turns.upcoming(me, 3), []);
  assert.equal(fair.LOOK_AHEAD_TURNS, 64);
});
