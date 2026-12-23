// The node code of release v11.2.1 and the node code of this tree are given the same blocks, and
// must say the same of each: taken or refused, the same tip, the same state, byte for byte.
// Nodes are updated one by one, so both kinds share one chain for days: a block that one kind
// takes and the other refuses would part them.
//
// The older node here is not a stand-in. The folder crypto/qr_dev/v11_2_1/qr is crypto/qr exactly
// as that release has it, every file (checked below by one hash over all of them), so its
// QNode runs on its own ledger, payout, share DAG, mempool and block code. Only what it imports
// from outside that folder (the hash library's two modules) is this tree's, through the two
// files beside the folder. Both kinds run with the developer network's stand-in proofs and hash.
//
// What is given to both:
//   1. a chain with every shape of block the kit can make, mined by a node of this tree, and
//      such a chain mined by a node of the release: each block fresh and in a sync, and the
//      whole chain in one sync;
//   2. bad copies of each block under its honest header, and headers that break a rule;
//   3. a heavier chain to a node on another one, whole, and with a bad block in it;
//   4. the blocks of another chain one by one, as fresh blocks that do not build on the tip, in
//      order and out of it, with headers that break a rule, until that chain is the heavier;
//   5. a block that seats a share dated ahead of the clock, and the same block when its time
//      has come;
//   6. a heavier branch beside the tip that cannot be taken, for a batch of a size no rule allows
//      and for a seat dated ahead of the clock: its last block given, given again at once, and
//      again when this tree would try the branch once more, and then a branch that can be taken.
// (crypto/qr_peer_v1121_compat.test.js is the other half: the release's peer layer and this
// tree's on one link. It runs on this tree's node code and says nothing of block rules.)
// Not given here: a whole node of the release on a link with one of this tree, with blocks
// that one of them refuses (the other half has the link, with blocks both take); a body without
// its proofs (no chain here is deep enough for one); and the work
// a mainnet node does ahead and off its thread, with the real proofs and hash, which both kinds
// do here with the stand-ins (crypto/qr_binius_ahead.test.js, crypto/qr_pow_later.test.js and
// crypto/qr_node_work_ahead.test.js have that for this tree).
import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readdirSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

import * as kitNow from './qr/dev_kit.js';
import * as dagNow from './qr/share_dag.js';
import * as blockNow from './qr/block.js';
import * as codecNow from './qr/state_codec.js';
import { blockBytes } from './qr/ledger.js';
import { REORG_AGAIN_MS } from './qr/node.js';
import * as kitOld from './qr_dev/v11_2_1/qr/dev_kit.js';
import * as dagOld from './qr_dev/v11_2_1/qr/share_dag.js';
import * as blockOld from './qr_dev/v11_2_1/qr/block.js';
import * as codecOld from './qr_dev/v11_2_1/qr/state_codec.js';

const HERE = dirname(fileURLToPath(import.meta.url));
const KINDS = {
  'this tree': { kit: kitNow, dag: dagNow, block: blockNow, codec: codecNow },
  'v11.2.1': { kit: kitOld, dag: dagOld, block: blockOld, codec: codecOld },
};
const { attackServed, attackHeader } = kitNow;
const { headerId } = blockNow;

// One hash over the 40 files of crypto/qr at the tag v11.2.1: the SHA-256 of the lines
// "<SHA-256 of the file> <its name>\n", by name. From the tag:
//   git ls-tree -r --name-only v11.2.1 -- crypto/qr   and   git show v11.2.1:<path> | sha256sum
const V1121_QR_FILES = 40;
const V1121_QR_SHA256 = '0d31e70f56f1ddfd32dd3981ceedbc2be447be0cc1aec013be6fe2ec8a8262f5';

test('the fixture is crypto/qr of release v11.2.1, every file, byte for byte', () => {
  const dir = join(HERE, 'qr_dev', 'v11_2_1', 'qr');
  const names = readdirSync(dir).sort();
  const lines = names.map((name) => `${createHash('sha256').update(readFileSync(join(dir, name))).digest('hex')} ${name}\n`);
  assert.equal(names.length, V1121_QR_FILES);
  assert.equal(createHash('sha256').update(lines.join('')).digest('hex'), V1121_QR_SHA256);
  // And the two kinds are two programs: neither is the other's class.
  assert.notEqual(kitOld.devNode, kitNow.devNode);
  assert.notEqual(Object.getPrototypeOf(kitOld.devNode().node), Object.getPrototypeOf(kitNow.devNode().node));
});

const stateOf = (kind, node) => KINDS[kind].codec.encodeState(node.dumpState());
const flipped = (b) => {
  const c = Buffer.from(b);
  c[c.length - 1] ^= 1;
  return c;
};

// A chain with every shape of block the kit can make, mined by a node of that kind with that
// kind's own kit: shares seated one at a time and through a pool, a block that seats 40, a share
// of the node's own pool, empty blocks, claims, a send, locks, the three Reserve transactions,
// a batch.
const made = new Map();
function everyShape(kind) {
  if (made.has(kind)) return made.get(kind);
  const { kit, dag: dagOf } = KINDS[kind];
  const { node, clock } = kit.devNode();
  const { ledger } = node;
  const [alice, bob, pool] = [kit.walletKeys(), kit.walletKeys(), kit.walletKeys()];
  const miner = kit.honestNodeMiner({ node, keys: alice, clock });
  const coinOf = (note, at, index) => ({ keys: alice, note: { ...note, d: alice.address(at).d }, index });
  const send = (what, ...list) => {
    for (const tx of list) assert.deepEqual(node.submitTx(tx), { ok: true }, what);
    const mined = miner.mineIn(list, { limit: ledger.blockBytesLimit() });
    assert.equal(mined.txs.length, list.length, what);
    miner.settle();
    return { r: mined.r, at: list.map((tx) => miner.placed(mined, tx)) };
  };
  for (let i = 0; miner.credits.length < 40; i++) {
    const template = node.height > 0 ? { ...node.block(node.height).template } : null;
    miner.mine({ seats: template && i % 2 === 0 ? [kit.honestDagShare({ dag: node.dag, keys: bob, tier: i % 5, template, ...(i % 6 === 0 ? { feeBps: dagOf.POOL_FEE_RATES_BPS[i % 4], poolKeys: pool } : {}) })] : [] });
  }
  const template = { ...node.block(node.height).template };
  miner.mine({ seats: Array.from({ length: 40 }, () => kit.honestDagShare({ dag: node.dag, keys: bob, tier: 1, template })) });
  const timeMs = node.tip.timeMs + 60_000n;
  clock.ms = timeMs;
  const pooled = kit.honestDagShare({ dag: node.dag, keys: bob, timeMs, tier: dagOf.shareFloorTier(node.dag.bitsRule(node.tip, timeMs)), template: { ...node.candidate({ timeMs, seats: [] }).template } });
  assert.equal(node.submitShare(pooled.wire).ok, true);
  assert.equal(miner.mine({ pool: true }).block.seats.length, 1);
  miner.settle();

  const credits = miner.credits.splice(0, 40);
  const claims = Array.from({ length: 5 }, (_, i) => kit.honestQClaim({ ledger, shares: credits.slice(8 * i, 8 * i + 8), addr: alice.address(0).addr, fee: 10n }));
  const claimed = send('claims', ...claims.map((c) => c.tx));
  const coins = claims.map((c, i) => coinOf(c.note, 0, claimed.at[i].positions[0]));
  const pay = (coin) => ({ inputs: [coin], fee: 100n, outputs: [{ addr: bob.address(1).addr, value: 1_000n }, { addr: alice.address(2).addr, value: coin.note.value - 1_100n }] });
  const spend = kit.honestQTx({ ledger, ...pay(coins[0]) });
  const spent = send('a send', spend.tx);
  const change = coinOf(spend.notes[1], 2, spent.at[0].positions[1]);
  const owner = alice.address(5);
  const lock = (coin) => kit.honestQLockTx({ ledger, inputs: [coin], locks: 1, unit: 0, owner: owner.addr, changeAddr: alice.address(6).addr, fee: 100n });
  const lockedState = (built, { r, at }) => kit.honestLockStates({ built, positions: at[0].lockPositions, terms: r.lockTerms, keys: alice, d: owner.d })[0];
  const one = lock(coins[1]);
  const first = lockedState(one, send('a lock', one.tx));
  while ((ledger.lastEndedPeriod(0) ?? -1n) < first.lock.next) miner.mine();
  const stake = kit.honestQReserve({ ledger, mode: 'claim', lock: first, addr: alice.address(7).addr, fee: 100n });
  const staked = send('a Reserve claim', stake.tx);
  while (!ledger.reserveEpoch().waiting) miner.mine();
  const two = lock(coins[2]);
  const opener = lockedState(two, send('the lock that opens an epoch', two.tx));
  send('a vote', kit.honestQReserve({ ledger, mode: 'vote', lock: opener, choice: 'up', input: change, addr: alice.address(8).addr, fee: 100n }).tx);
  send('a withdrawal', kit.honestQReserve({ ledger, mode: 'withdraw', lock: { ...stake.next, index: staked.at[0].lockPositions[0] }, addr: alice.address(9).addr, fee: 100n }).tx);
  send('a batch', kit.honestQBatch({ ledger, spends: [pay(coins[3]), pay(coins[4])] }).batch);
  const w = { kind, node, clock, top: node.height, headers: node.headers(1, node.height), state: stateOf(kind, node) };
  made.set(kind, w);
  return w;
}

// A node of a kind, on a clock, empty.
const fresh = (kind, clock) => ({ kind, node: KINDS[kind].kit.devNode({ clock }).node });
// The ways a block comes to a node: { ok, reason }. Each kind reads the body with its own code.
const WAYS = {
  fresh: (n, header, served) => {
    let block;
    try {
      const { body, coinbase, template, shares, seats, next } = served;
      const txs = KINDS[n.kind].block.blockTxs(body, KINDS[n.kind].kit.referenceProofFromWire);
      block = { header, coinbase, template, shares, seats, next, txs };
    } catch (e) {
      return { ok: false, reason: `malformed:${e.message}` };
    }
    const { ok, reason } = n.node.acceptBlock(block);
    return { ok, reason };
  },
  'in a sync': (n, header, served) => {
    const { ok, reason } = n.node.syncChain([header], () => served);
    return { ok, reason };
  },
};
// Where a node is: all that the next block is judged on.
const placeOf = (n) => [n.node.height, n.node.tip.id.toString('hex')];
// One thing given to a node of each kind, in that way: both say the same and are at the same place.
function both(pair, way, header, served, what) {
  const said = pair.map((n) => WAYS[way](n, header, served));
  assert.equal(said[0].ok, said[1].ok, `${what}, ${way}: this tree says ${JSON.stringify(said[0])}, v11.2.1 says ${JSON.stringify(said[1])}`);
  assert.deepEqual(placeOf(pair[0]), placeOf(pair[1]), `${what}, ${way}`);
  return said[0].ok;
}
const sameState = (pair, what) => assert.ok(stateOf(pair[0].kind, pair[0].node).equals(stateOf(pair[1].kind, pair[1].node)), `${what}: the two states differ`);
const pairOn = (clock) => [fresh('this tree', clock), fresh('v11.2.1', clock)];

// Copies of a served block that are not the block: each breaks one thing.
function badCopies(w, height, served) {
  const header = w.headers[height - 1];
  const out = [
    ['a part more in its coinbase', (s) => attackServed(s, 'coinbase', (cb) => ({ ...cb, more: 1n }))],
    ['another template', (s) => attackServed(s, 'template.noteRoot', flipped)],
    ['its shares changed', (s) => attackServed(s, 'shares', (shares) => (shares.length > 0 ? [] : [{ header, coinbase: s.coinbase, template: s.template }]))],
  ];
  if (served.seats.length > 0) out.push(['no seat', (s) => attackServed(s, 'seats', () => [])], ['a seat given twice', (s) => attackServed(s, 'seats', (seats) => [seats[0], ...seats])]);
  if (served.body.items.length > 0) {
    out.push(
      ['its first item dropped', (s) => attackServed(s, 'body.items', (items) => items.slice(1))],
      ['its first item given twice', (s) => attackServed(s, 'body.items', (items) => [items[0], ...items])],
      ['a byte of a core', (s) => attackServed(s, 'core', flipped)],
    );
  } else {
    out.push(['the body of another block', (s) => attackServed(s, 'body', () => w.node.serve(w.withItems).body)]);
  }
  return out;
}
// Headers that are not the block's: each breaks one thing. (Most have no work left to show; a
// node must still say no, and stay where it is. Another nonce alone is not among them: with the
// stand-in hash such a header may well show its work, and is then a block as good as the first.)
const badHeaders = (header) => [
  ['a time ten years on', attackHeader(header, 'timeMs', (t) => t + 315_360_000_000n)],
  ['a time before its parent', attackHeader(header, 'timeMs', () => 1n)],
  ['other bits', attackHeader(header, 'bits', (bits) => bits + 1)],
  ['another parent', attackHeader(header, 'prev', flipped)],
  ['another body', attackHeader(header, 'bodyRoot', flipped)],
];

for (const maker of Object.keys(KINDS)) {
  test(`a chain mined by a node of ${maker}: each block, and bad copies of it, to a node of each kind, fresh and in a sync`, () => {
    const w = everyShape(maker);
    w.withItems = Array.from({ length: w.top }, (_, i) => i + 1).find((h) => w.node.serve(h).body.items.length > 0);
    const pairs = { fresh: pairOn(w.clock), 'in a sync': pairOn(w.clock) };
    assert.deepEqual(placeOf(pairs.fresh[0]), placeOf(pairs.fresh[1]), 'the same genesis');
    let lies = 0;
    for (let height = 1; height <= w.top; height++) {
      const header = w.headers[height - 1];
      const served = () => w.node.serve(height);
      const { body, shares, seats } = served();
      // (Bad copies of the first blocks, of every one with anything in it, and of one in 25 of the rest.)
      const tried = height <= 3 || height % 25 === 0 || body.items.length + shares.length + seats.length > 0;
      for (const [way, pair] of Object.entries(pairs)) {
        if (tried) {
          for (const [what, copy] of badCopies(w, height, served())) {
            assert.equal(both(pair, way, header, copy(served()), `block ${height}, ${what}`), false, `block ${height}, ${what}, ${way}: taken`);
            lies += 1;
          }
          for (const [what, bad] of badHeaders(header)) {
            assert.equal(both(pair, way, bad, served(), `block ${height}, ${what}`), false, `block ${height}, ${what}, ${way}: taken`);
            lies += 1;
          }
        }
        assert.equal(both(pair, way, header, served(), `block ${height}`), true, `block ${height}, ${way}: refused`);
        assert.equal(pair[0].node.tip.id.toString('hex'), headerId(header).toString('hex'), `block ${height}, ${way}`);
        if (tried || height === w.top) sameState(pair, `block ${height}, ${way}`);
      }
    }
    assert.ok(lies > 200, `${lies} bad copies and headers were given`);
    for (const pair of Object.values(pairs)) for (const n of pair) assert.ok(stateOf(n.kind, n.node).equals(w.state), `a node of ${n.kind} ends on the miner's state`);
  });

  test(`a chain mined by a node of ${maker}: the whole of it in one sync, to a node of each kind; and a heavier chain to nodes on another, whole and with a bad block in it`, () => {
    const w = everyShape(maker);
    const whole = pairOn(w.clock);
    const said = whole.map((n) => n.node.syncChain(w.headers, (height) => w.node.serve(height)));
    assert.deepEqual(said.map((r) => r.ok), [true, true], JSON.stringify(said.map((r) => r.reason)));
    for (const n of whole) assert.ok(stateOf(n.kind, n.node).equals(w.state), `a node of ${n.kind}, in one sync`);

    // Two chains from one place: the node's own goes on for three blocks, the other for six.
    const { kit } = KINDS[maker];
    const FORK = 20;
    const branch = (count) => {
      const { node, clock } = kit.devNode({ clock: { ms: w.clock.ms } });
      assert.equal(node.syncChain(w.headers.slice(0, FORK), (height) => w.node.serve(height)).ok, true);
      clock.ms = node.tip.timeMs;
      const miner = kit.honestNodeMiner({ node, keys: kit.walletKeys(), clock });
      for (let i = 0; i < count; i++) miner.mine();
      return { node, clock };
    };
    const [short, long] = [branch(3), branch(6)];
    assert.ok(long.node.work > short.node.work);
    const onShort = () => {
      const pair = pairOn(long.clock);
      for (const n of pair) assert.equal(n.node.syncChain(short.node.headers(1), (height) => short.node.serve(height)).ok, true);
      sameState(pair, 'on the shorter chain');
      return pair;
    };
    // (A node takes another chain in place of its own from the genesis on, whole or not at all.)
    const heavier = long.node.headers(1);
    // The heavier chain as it is: both go over to it.
    const over = onShort();
    const went = over.map((n) => n.node.syncChain(heavier, (height) => long.node.serve(height)));
    assert.deepEqual(went.map((r) => r.ok), [true, true], JSON.stringify(went.map((r) => r.reason)));
    assert.deepEqual(placeOf(over[0]), placeOf(over[1]));
    assert.equal(over[0].node.tip.id.toString('hex'), long.node.tip.id.toString('hex'));
    sameState(over, 'on the heavier chain');
    // With a bad copy of one of its blocks, early, in the middle or last: both say no, and both
    // are at the same place with the same state afterwards, whichever place that is.
    for (const at of [FORK + 1, FORK + 4, FORK + 6]) {
      const pair = onShort();
      const lied = pair.map((n) => n.node.syncChain(heavier, (height) => (height === at ? attackServed(long.node.serve(height), 'coinbase', (cb) => ({ ...cb, more: 1n })) : long.node.serve(height))));
      assert.deepEqual(lied.map((r) => r.ok), [false, false], `a bad block at ${at}`);
      assert.deepEqual(placeOf(pair[0]), placeOf(pair[1]), `a bad block at ${at}`);
      sameState(pair, `a bad block at ${at}`);
      assert.equal(pair[0].node.tip.id.toString('hex'), short.node.tip.id.toString('hex'), `a bad block at ${at}: the node's own chain stands`);
      // And the chain as it is, given afterwards, is taken by both.
      const then = pair.map((n) => n.node.syncChain(heavier, (height) => long.node.serve(height)));
      assert.deepEqual(then.map((r) => r.ok), [true, true], `after a bad block at ${at}: ${JSON.stringify(then.map((r) => r.reason))}`);
      assert.equal(pair[1].node.tip.id.toString('hex'), long.node.tip.id.toString('hex'));
      sameState(pair, `after a bad block at ${at}`);
    }
  });
}

// ---- Blocks that are whole and break one rule ----

// A bad copy under an honest header is stopped where a block is held to its header. What the
// rules beneath say shows only on a block that is mined whole around the one thing it breaks:
// its header names exactly what it holds, and shows its work.
let ruled = null;
function ruleWorld() {
  if (ruled) return ruled;
  const kit = kitNow;
  const { node, clock } = kit.devNode();
  const [alice, bob] = [kit.walletKeys(), kit.walletKeys()];
  const { ledger } = node;
  const miner = kit.honestNodeMiner({ node, keys: alice, clock });
  while (miner.credits.length < 3) miner.mine();
  miner.settle();
  const { d, addr } = alice.address(0);
  const claims = miner.credits.splice(0, 3).map((share) => kit.honestQClaim({ ledger, shares: [share], addr, fee: 1n }));
  for (const c of claims) assert.deepEqual(node.submitTx(c.tx), { ok: true });
  const mined = miner.mineHeld({ limit: ledger.blockBytesLimit() });
  miner.settle();
  const coins = claims.map((c) => ({ keys: alice, note: { ...c.note, d }, index: miner.placed(mined, c.tx).positions[0] }));
  const pay = (coin, fee) => kit.honestQTx({ ledger, inputs: [coin], fee, outputs: [{ addr: bob.address(1).addr, value: 1_000n }, { addr: alice.address(2).addr, value: coin.note.value - 1_000n - fee }] }).tx;
  const paid = pay(coins[0], 100n);
  assert.deepEqual(node.submitTx(paid), { ok: true });
  assert.equal(miner.mine({ limit: ledger.blockBytesLimit() }).next.length, 1);
  const base = node.height;
  const share = () => kit.honestDagShare({ dag: node.dag, keys: bob, tier: 1, template: { ...node.block(base).template } });
  const timeMs = node.tip.timeMs + 90_000n;
  clock.ms = timeMs;
  const tier = dagNow.shareTopTier(node.dag.bitsRule(node.tip, timeMs));
  // The next block on that chain, mined whole, honest or with one thing broken.
  const block = (broken = {}, more = {}) => kit.honestNodeBlock({ node, keys: alice, seats: [share()], timeMs, tier, limit: ledger.blockBytesLimit(), ...more }, broken).block;
  ruled = { node, clock, base, block, alice, bob, coins: coins.slice(1), paid, again: pay(coins[0], 100n), other: pay(coins[1], 100n), stray: () => share().wire, bits: node.dag.bitsRule(node.tip, timeMs), timeMs };
  return ruled;
}
// Of the blocks below, the ones that break no rule: every node takes them.
const TAKEN_ALL_THE_SAME = [
  'a coinbase of another tier',
  'a list for the next block that names what no node holds',
  'a time one ms on from the honest one, on the same parts',
  'no transaction where the tip named one',
  'the shares the tip seated left out',
];
const bent = (v) => (Buffer.isBuffer(v) ? flipped(v) : typeof v === 'bigint' ? v + 1n : v + 1);

test('a block mined whole around one broken rule, to a node of each kind, fresh and in a sync: every part its template names, its transactions, its shares and seats, its time, its difficulty, its work', () => {
  const w = ruleWorld();
  const honest = w.block();
  assert.deepEqual([honest.txs.length, honest.seats.length], [1, 1]);
  const breaks = [];
  // The block mined whole with exactly one named part of it changed.
  const broke = (part, change) => w.block({ [part]: change });
  // A block whose transactions are these: its template is made for their bytes, so the header names
  // them, and for the rest says what the honest block says. (The node's own candidate makes no
  // block of transactions that break a rule.)
  const withTxs = (change) => {
    const txs = change(honest.txs);
    const body = blockNow.blockBody(txs, kitNow.referenceProofWire);
    return { ...w.block({ template: (t) => ({ ...blockNow.bodyTemplate(body, t), dagRoot: t.dagRoot }) }), txs };
  };
  // The honest block's parts under a header of another time, mined whole.
  const atTime = (timeMs) => {
    const own = kitNow.honestDagShare({ dag: w.node.dag, keys: kitNow.walletKeys(), tier: dagNow.shareTopTier(w.bits), template: honest.template, timeMs, asBlock: true }, { bits: w.bits });
    return { ...honest, ...own.wire };
  };
  // Every part the template names, each alone.
  for (const key of blockNow.TEMPLATE_KEYS) breaks.push([`template: ${key}`, () => w.block({ template: (t) => ({ ...t, [key]: bent(t[key]) }) })]);
  breaks.push(
    ['no transaction where the tip named one', () => broke('txs', () => [])],
    ['a transaction the tip did not name', () => broke('txs', (txs) => [...txs, w.other])],
    ['another in place of the one the tip named', () => broke('txs', () => [w.other])],
    ['the same note spent twice', () => withTxs((txs) => [...txs, w.again])],
    ['its transaction twice', () => withTxs((txs) => [...txs, ...txs])],
    ['a transaction with another fee', () => withTxs(([tx]) => [kitNow.attackQTx(tx, 'fee', (fee) => fee + 1n)])],
    ['a transaction with another note', () => withTxs(([tx]) => [kitNow.attackQTx(tx, 'cms', ([a, b]) => [a, flipped(b)])])],
    ['a transaction with another nullifier', () => withTxs(([tx]) => [kitNow.attackQTx(tx, 'nfs', () => w.other.nfs)])],
    ['a transaction whose proof is another one\'s', () => withTxs(([tx]) => [kitNow.attackQTx(tx, 'proof', () => w.other.proof)])],
    ['a list for the next block that names what no node holds', () => w.block({ next: () => [Buffer.alloc(blockNow.NEXT_DIGEST_BYTES, 7)] })],
    ['the shares the tip seated left out', () => w.block({ shares: () => [] })],
    ['a share the tip did not seat', () => w.block({ shares: (shares) => [...shares, w.stray()] })],
    ['a seat twice', () => w.block({ seats: ([seat]) => [seat, seat] })],
    ['a seat on another template', () => w.block({ seats: ([seat]) => [{ ...seat, template: { ...seat.template, noteRoot: flipped(seat.template.noteRoot) } }] })],
    ['a seat with another coinbase', () => broke('seats', ([seat]) => [kitNow.attackDagWire(seat, 'coinbase', (cb) => kitNow.attackDagWire(cb, 'commitment', flipped))])],
    ['other bits', () => w.block({ bits: w.bits + 1 })],
    ['easier bits', () => w.block({ bits: w.bits - 1 })],
    // (A hash that misses the block's target and still meets its coinbase's tier: a lower tier than the top one.)
    ['work that misses its target', () => w.block({ work: 'unmet' }, { tier: dagNow.shareFloorTier(w.bits) })],
    ['another parent', () => w.block({ prev: Buffer.alloc(48, 9) })],
    ['a coinbase of another tier', () => w.block({ coinbase: { tier: 0 } })],
    ['the time of its parent', () => atTime(w.node.tip.timeMs)],
    ['a time before its parent', () => atTime(w.node.tip.timeMs - 1n)],
    ['a time a day on', () => atTime(w.timeMs + 86_400_000n)],
    ['a time one ms on from the honest one, on the same parts', () => atTime(w.timeMs + 1n)],
  );
  const level = () => {
    const pair = pairOn(w.clock);
    for (const n of pair) assert.equal(n.node.syncChain(w.node.headers(1, w.base), (h) => w.node.serve(h)).ok, true);
    return pair;
  };
  const servedOf = (b) => ({ coinbase: b.coinbase, template: b.template, shares: b.shares, seats: b.seats, next: b.next, body: blockNow.blockBody(b.txs, kitNow.referenceProofWire) });
  const built = [];
  const taken = new Set();
  const refusedBy = new Set();
  for (const [what, make] of breaks) {
    let b;
    try {
      b = make();
    } catch (e) {
      // (What the kit cannot put into a block at all is no block to give.)
      assert.match(e.message, /^qr_/, what);
      continue;
    }
    built.push(what);
    for (const way of Object.keys(WAYS)) {
      const pair = level();
      const before = stateOf(pair[0].kind, pair[0].node);
      // (Not every one of them breaks a rule: a block may hold less than the tip named. Such a
      // block is taken by both, and both then hold the same state. Which they are is said below.)
      if (both(pair, way, b.header, servedOf(b), what)) {
        taken.add(what);
        sameState(pair, `${what}, ${way}`);
        continue;
      }
      const again = pair.map((n) => WAYS[way](n, b.header, servedOf(b)));
      assert.deepEqual(again.map((r) => r.ok), [false, false], `${what}, ${way}, given again`);
      refusedBy.add(again[1].reason);
      for (const n of pair) assert.ok(stateOf(n.kind, n.node).equals(before), `${what}, ${way}: a node of ${n.kind} is where it was`);
      // The honest block is then taken by both.
      assert.equal(both(pair, way, honest.header, servedOf(honest), `after ${what}`), true, `after ${what}, ${way}`);
      sameState(pair, `after ${what}, ${way}`);
    }
  }
  // All of them are blocks, and the rules that refuse them are many: not one early check that
  // stops them all.
  assert.deepEqual(built, breaks.map(([what]) => what), 'every one of them was built');
  assert.ok(refusedBy.size >= 8, `refused for: ${[...refusedBy].join(', ')}`);
  assert.deepEqual([...taken].sort(), TAKEN_ALL_THE_SAME, `refused for: ${[...refusedBy].join(', ')}; not built: ${breaks.map(([x]) => x).filter((x) => !built.includes(x)).join('; ')}`);
});

test('the blocks of another chain, one by one as fresh blocks that do not build on the tip, in order and out of it, to a node of each kind: both say the same of each, and both go over when it is the heavier', () => {
  const w = everyShape('this tree');
  const FORK = 20;
  const branch = (count) => {
    const { node, clock } = kitNow.devNode({ clock: { ms: w.clock.ms } });
    assert.equal(node.syncChain(w.headers.slice(0, FORK), (height) => w.node.serve(height)).ok, true);
    clock.ms = node.tip.timeMs;
    const miner = kitNow.honestNodeMiner({ node, keys: kitNow.walletKeys(), clock });
    for (let i = 0; i < count; i++) miner.mine();
    return { node, clock };
  };
  const [short, long] = [branch(3), branch(6)];
  assert.ok(long.node.work > short.node.work);
  const onShort = () => {
    const pair = pairOn(long.clock);
    for (const n of pair) assert.equal(n.node.syncChain(short.node.headers(1), (height) => short.node.serve(height)).ok, true);
    return pair;
  };
  const give = (pair, height, what) => both(pair, 'fresh', long.node.headers(height, height)[0], long.node.serve(height), `${what}: block ${height} of the other chain`);
  // In order: each block of the other chain as it comes, with bad headers of it before.
  const pair = onShort();
  const said = [];
  for (let height = FORK + 1; height <= FORK + 6; height++) {
    for (const [what, bad] of badHeaders(long.node.headers(height, height)[0])) both(pair, 'fresh', bad, long.node.serve(height), `off the tip, block ${height}, ${what}`);
    said.push(give(pair, height, 'in order'));
    sameState(pair, `in order, block ${height}`);
  }
  // (Both are on the heavier chain at its end, or both are not: and here both are.)
  assert.deepEqual(pair.map((n) => n.node.tip.id.toString('hex')), [long, long].map((x) => x.node.tip.id.toString('hex')), `both went over (${JSON.stringify(said)})`);
  // The first chain's last block again, which is off the tip now: the same from both.
  both(pair, 'fresh', short.node.headers(FORK + 3, FORK + 3)[0], short.node.serve(FORK + 3), 'the block that was the tip, given again');
  sameState(pair, 'after the old tip again');
  // Out of order: a block whose parent the node has not got, then the rest, the last first.
  const other = onShort();
  for (const height of [FORK + 3, FORK + 6, FORK + 1, FORK + 2, FORK + 5, FORK + 4, FORK + 3, FORK + 6, FORK + 5, FORK + 4, FORK + 5, FORK + 6]) {
    give(other, height, 'out of order');
    sameState(other, `out of order, block ${height}`);
  }
  // (And with the rest given once more behind their parent, both have gone over here too.)
  assert.deepEqual(other.map((n) => n.node.tip.id.toString('hex')), [long, long].map((x) => x.node.tip.id.toString('hex')), 'both went over, out of order');
});

test('a block that seats a share dated ahead of the clock, and the same block when its time has come, to a node of each kind: both say the same each time', () => {
  const w = ruleWorld();
  const kit = kitNow;
  const servedOf = (b) => ({ coinbase: b.coinbase, template: b.template, shares: b.shares, seats: b.seats, next: b.next, body: blockNow.blockBody(b.txs, kitNow.referenceProofWire) });
  const AHEAD = 2n * 3_600_000n;
  const early = kit.honestDagShare({ dag: w.node.dag, keys: kit.walletKeys(), tier: 1, template: { ...w.node.block(w.base).template }, timeMs: w.timeMs + AHEAD });
  const was = w.clock.ms;
  // (The block is put together when the seat's time has come, since no node makes one before;
  // it is the block of the honest time all the same.)
  w.clock.ms = was + AHEAD + 60_000n;
  let block;
  try {
    block = kit.honestNodeBlock({ node: w.node, keys: kit.walletKeys(), seats: [early], timeMs: w.timeMs, tier: dagNow.shareTopTier(w.bits), limit: w.node.ledger.blockBytesLimit() }).block;
  } finally {
    w.clock.ms = was;
  }
  try {
    for (const way of Object.keys(WAYS)) {
      w.clock.ms = was;
      const pair = pairOn(w.clock);
      for (const n of pair) assert.equal(n.node.syncChain(w.node.headers(1, w.base), (h) => w.node.serve(h)).ok, true);
      const first = both(pair, way, block.header, servedOf(block), 'a seat dated two hours on');
      sameState(pair, `a seat dated ahead, ${way}`);
      // Its time has come: the same block, given again.
      w.clock.ms = was + AHEAD + 60_000n;
      const then = both(pair, way, block.header, servedOf(block), 'the same block when the seat\'s time has come');
      sameState(pair, `the seat's time has come, ${way}`);
      assert.deepEqual([first, then], [false, true], `${way}: refused while the seat is ahead, taken after`);
    }
  } finally {
    w.clock.ms = was;
  }
});

test('a body whose proofs are not this block\'s own, given to a node of each kind, is refused by both', () => {
  const w = everyShape('this tree');
  const height = Array.from({ length: w.top }, (_, i) => i + 1).filter((h) => w.node.serve(h).body.items.length > 0);
  assert.ok(height.length >= 2);
  const [a, b] = height;
  const other = w.node.serve(b).body.items[0];
  for (const way of Object.keys(WAYS)) {
    const pair = pairOn(w.clock);
    for (const n of pair) assert.equal(n.node.syncChain(w.headers.slice(0, a - 1), (h) => w.node.serve(h)).ok, true);
    assert.equal(both(pair, way, w.headers[a - 1], attackServed(w.node.serve(a), 'proof', () => other.proof), 'the proof of another item'), false);
    assert.equal(both(pair, way, w.headers[a - 1], w.node.serve(a), 'the block as it is'), true);
    sameState(pair, way);
  }
});

// A heavier branch beside the tip whose last block cannot be taken. A node of this tree tries
// such a branch once on a tip and says for a while that it was tried; a node of the release
// judges it each time, or remembers its last block as bad where the block itself broke a rule
// of size. Neither takes it, and both are where they were, each time; and both go
// over to a branch that can be taken.
test('a heavier branch beside the tip that cannot be taken, given to a node of each kind, again at once and again after a while, and then one that can: both say the same each time', () => {
  const w = ruleWorld();
  const kit = kitNow;
  const servedOf = (b) => ({ coinbase: b.coinbase, template: b.template, shares: b.shares, seats: b.seats, next: b.next, body: blockNow.blockBody(b.txs, kitNow.referenceProofWire) });
  const AHEAD = 2n * 3_600_000n;
  const was = w.clock.ms;
  const t2 = w.timeMs + 90_000n;
  const come = w.timeMs + AHEAD + 60_000n;
  try {
    for (const how of ['size', 'late']) {
      w.clock.ms = was;
      const tip = w.block();
      // The branch is mined at a node of its own, on the same chain.
      const side = kit.devNode({ clock: w.clock }).node;
      assert.equal(side.syncChain(w.node.headers(1, w.base), (h) => w.node.serve(h)).ok, true);
      const top = (timeMs) => dagNow.shareTopTier(side.dag.bitsRule(side.tip, timeMs));
      let b1;
      let b2;
      let good = null;
      let refusal;
      if (how === 'size') {
        b1 = w.block({}, { timeMs: w.timeMs + 1n });
        w.clock.ms = t2;
        assert.equal(side.acceptBlock(b1).ok, true);
        good = kit.honestNodeBlock({ node: side, keys: w.alice, timeMs: t2, tier: top(t2) }).block;
        const pay = (coin) => ({ inputs: [coin], fee: 100n, outputs: [{ addr: w.bob.address(1).addr, value: 1_000n }, { addr: w.alice.address(2).addr, value: coin.note.value - 1_100n }] });
        const { batch } = kit.honestQBatch({ ledger: side.ledger, spends: w.coins.map(pay) });
        const nine = kit.attackQTx(batch, 'txs', ([one]) => Array(9).fill(one));
        const roots = blockNow.tierRoots(blockNow.blockBody([nine], kit.referenceProofWire));
        const bytes = BigInt(blockBytes([nine], kit.referenceProofBytes));
        const { block } = kit.attackNodeBlock({ node: side, keys: w.bob, timeMs: t2, tier: top(t2) }, 'template', (own) => ({
          ...own, coreRoot: roots.core, deliveryRoot: roots.delivery, proofRoot: roots.proof, items: 1n, bytes: own.bytes + bytes,
        }));
        b2 = kit.attackDagWire(block, 'txs', () => [nine]);
        refusal = 'reorg_refused:malformed:qr_batch_size';
      } else {
        const early = kit.honestDagShare({ dag: w.node.dag, keys: kit.walletKeys(), tier: 1, template: { ...w.node.block(w.base).template }, timeMs: w.timeMs + AHEAD });
        w.clock.ms = come;
        b1 = kit.honestNodeBlock({ node: w.node, keys: kit.walletKeys(), seats: [early], timeMs: w.timeMs, tier: dagNow.shareTopTier(w.bits), limit: w.node.ledger.blockBytesLimit() }).block;
        assert.equal(side.acceptBlock(b1).ok, true);
        b2 = kit.honestNodeBlock({ node: side, keys: w.alice, timeMs: t2, tier: top(t2) }).block;
        refusal = 'reorg_refused:seat:share_time_ahead';
      }
      w.clock.ms = t2;
      const pair = pairOn(w.clock);
      for (const n of pair) assert.equal(n.node.syncChain(w.node.headers(1, w.base), (h) => w.node.serve(h)).ok, true);
      assert.equal(both(pair, 'fresh', tip.header, servedOf(tip), `${how}: the tip`), true);
      // Its first block has the tip's work: held beside it by both.
      assert.equal(both(pair, 'fresh', b1.header, servedOf(b1), `${how}: the branch's first block`), true);
      sameState(pair, `${how}: the first block held`);
      const before = pair.map((n) => stateOf(n.kind, n.node));
      // What each says of the last block, and that both are where they were.
      const given = (what) => {
        const said = pair.map((n) => WAYS.fresh(n, b2.header, servedOf(b2)));
        assert.deepEqual(said.map((r) => r.ok), [false, false], `${how}, ${what}: ${JSON.stringify(said)}`);
        pair.forEach((n, i) => assert.ok(stateOf(n.kind, n.node).equals(before[i]), `${how}, ${what}: a node of ${n.kind} is where it was`));
        sameState(pair, `${how}, ${what}`);
        // (What the release says, each time.)
        assert.equal(said[1].reason, how === 'size' && what !== 'first' ? 'block_known_bad' : refusal, `${how}, ${what}: v11.2.1`);
        return said[0].reason;
      };
      assert.equal(given('first'), refusal);
      assert.equal(given('again at once'), 'reorg_tried');
      w.clock.ms = t2 + REORG_AGAIN_MS - 1n;
      assert.equal(given('again within the wait'), 'reorg_tried');
      w.clock.ms = t2 + REORG_AGAIN_MS;
      assert.equal(given('again after the wait'), refusal);
      // A branch that can be taken: an honest block in the place of the last, or the same block
      // when the seat's time has come. Both go over.
      if (how === 'late') w.clock.ms = come;
      const last = good ?? b2;
      assert.equal(both(pair, 'fresh', last.header, servedOf(last), `${how}: a branch that can be taken`), true);
      sameState(pair, `${how}: gone over`);
      assert.deepEqual(pair.map((n) => n.node.tip.id.toString('hex')), [last, last].map((b) => headerId(b.header).toString('hex')), `${how}: both went over`);
    }
  } finally {
    w.clock.ms = was;
  }
});
