// A supply replay saved whole and restored (Owner card C-1285 item 2; the pool lanes' Supply
// P2-1). After a reorg the pool's circulation replay started again from genesis, and the figures
// stayed pending for as long as the replay took. replay.dump() gives the replay's whole state as
// one value, and supplyReplay(network, { from }) a replay that starts from it and from then on
// goes as the replay that made it: from a dump at or below the fork, a reorg replays only the
// blocks of the branch. The dump is a head naming its form, its version and the network (name,
// book, genesis), then the ledger, the share DAG, the payout and the replay's own state, each
// with its length and SHA-256; any other dump is refused, by a fixed code.
//
// The chain here moves every part of that state: shares of another miner committed by blocks,
// credit paid and matured, a block over the size median (its penalty released over the blocks
// after it), Reserve locks made on terms that start after their block, the periods' room, a
// claim, a deposit, a vote, a withdrawal and a ballot that moves the hash bonus. A second node
// takes its first blocks and then mines a branch of its own: the chain a reorg goes to.
import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { bookId } from './qr/params.js';
import { RESERVE_PERIODS } from './qr/reserve.js';
import { headerId, decodeHeader } from './qr/block.js';
import { shareFloorTier, SHARE_VALID_BLOCKS } from './qr/share_dag.js';
import { encodeState, decodeState } from './qr/state_codec.js';
import * as supply from './qr/supply.js';
import { walletKeys, devNode, honestNodeMiner, honestQClaim, honestQTx, honestQLockTx, honestLockStates, honestQReserve, honestDagShare, attackServed } from './qr/dev_kit.js';

const { supplyReplay, replayHolds, SUPPLY_DUMP_MAGIC, SUPPLY_DUMP_VERSION, SUPPLY_DUMP_REFUSALS } = supply;
const digest = (b) => createHash('sha256').update(b).digest('hex');
const hex = (b) => b.toString('hex');
const served = (node) => (h) => node.block(h);
const timeOf = (block) => decodeHeader(block.header).timeMs;
const refused = (code) => ({ message: `qr_supply_dump_${code}` });
const ANY_REFUSAL = { message: /^qr_supply_dump_[a-z]+$/ };

// Shares of another miner on a node's tip, seated by one block and committed by the next: the
// height of the block that commits them, and their wires.
function commitShares({ node, clock, miner, keys }, n) {
  const timeMs = node.tip.timeMs + 60_000n;
  clock.ms = timeMs;
  const made = node.candidate({ timeMs, seats: [] });
  assert.equal(made.ok, true, made.reason);
  const wires = [];
  for (let i = 0; i < n; i++) {
    const share = honestDagShare({ dag: node.dag, keys, tier: shareFloorTier(made.bits), template: made.template, timeMs });
    assert.deepEqual(node.submitShare(share.wire), { ok: true, id: share.id });
    wires.push(share.wire);
  }
  miner.mine({ pool: true });
  const committing = miner.mine({ pool: true });
  assert.equal(committing.block.shares.length, n);
  return { height: node.height, wires };
}

let chain = null;
// One chain for the file, and a branch off it: built once, only read by the tests.
function built() {
  if (chain) return chain;
  const { node, clock } = devNode();
  const { ledger } = node;
  const alice = walletKeys();
  const bob = walletKeys();
  // Every block the chain took, in order: the branch node is given the first of them.
  const taken = [];
  const accept = (block) => {
    const r = node.acceptBlock(block);
    if (r.ok) taken.push(block);
    return r;
  };
  const miner = honestNodeMiner({ node, keys: alice, clock, accept });
  let at = 10;
  const fresh = () => alice.address((at += 1));
  const coinOf = (note, a, index) => ({ keys: alice, note: { ...note, d: a.d }, index });
  const send = (...txList) => {
    for (const tx of txList) assert.deepEqual(node.submitTx(tx), { ok: true });
    // R163: the next block names them, and the block after it holds them.
    const mined = miner.mineIn(txList, { limit: ledger.blockBytesLimit() });
    const height = node.height;
    miner.settle();
    return { r: mined.r, height, at: txList.map((tx) => miner.placed(mined, tx)) };
  };
  while (miner.credits.length < 32) miner.mine();
  miner.settle();
  const to = alice.address(0);
  const claims = Array.from({ length: 4 }, () => honestQClaim({ ledger, shares: miner.credits.splice(0, 8), addr: to.addr, fee: 10n }));
  const claimed = send(...claims.map((c) => c.tx));
  const coins = claims.map((c, i) => coinOf(c.note, to, claimed.at[i].positions[0]));
  const shares = commitShares({ node, clock, miner, keys: bob }, 2);
  // 27 coins of one share each, for the block over the size median below.
  while (miner.credits.length < 27) miner.mine();
  miner.settle();
  const singles = [];
  for (let k = 0; k < 3; k++) {
    const cs = Array.from({ length: 9 }, () => honestQClaim({ ledger, shares: miner.credits.splice(0, 1), addr: to.addr, fee: 10n }));
    const done = send(...cs.map((c) => c.tx));
    cs.forEach((c, i) => singles.push(coinOf(c.note, to, done.at[i].positions[0])));
  }
  // Epoch 0: two locks of pi SHE, on terms that start after the block that makes them.
  const owner = fresh();
  const lockTx = honestQLockTx({ ledger, inputs: coins.splice(0, 1), locks: 2, unit: 0, owner: owner.addr, changeAddr: fresh().addr, fee: 100n });
  const locked = send(lockTx.tx);
  const held = honestLockStates({ built: lockTx, positions: locked.at[0].lockPositions, terms: locked.r.lockTerms, keys: alice, d: owner.d });
  const moreShares = commitShares({ node, clock, miner, keys: bob }, 3);
  // One full period held: the first lock claims its locked return.
  const period = ledger.reserve.epochBlocks / RESERVE_PERIODS;
  while (ledger.height < (Number(held[0].lock.next) + 1) * period) miner.mine();
  miner.settle();
  const room = node.height;
  // A block over the size median: 25 spends of one-share coins (about 9 MiB, over the 6 MiB
  // median). Its penalty is released over the 100 blocks after it, past the fork.
  const pay = (coin) => ({ inputs: [coin], fee: 100n, outputs: [{ addr: fresh().addr, value: 400n }, { addr: fresh().addr, value: coin.note.value - 500n }] });
  const big = send(...singles.splice(0, 25).map((coin) => honestQTx({ ledger, ...pay(coin) }).tx));
  const claim = honestQReserve({ ledger, mode: 'claim', lock: held[0], addr: fresh().addr, fee: 100n });
  const claimedAt = send(claim.tx);
  for (let k = 0; k < 4; k++) miner.mine();
  const fork = node.height;
  // Epoch 0 ends; a deposit opens epoch 1, where the second lock votes up and the first is
  // withdrawn; epoch 1 ends with its ballot up.
  while (!ledger.reserveEpoch().waiting) miner.mine();
  miner.settle();
  send(honestQLockTx({ ledger, inputs: coins.splice(0, 1), locks: 1, unit: 0, owner: fresh().addr, changeAddr: fresh().addr, fee: 100n }).tx);
  const vote = honestQReserve({ ledger, mode: 'vote', lock: held[1], choice: 'up', input: coins[0], addr: fresh().addr, fee: 100n });
  send(vote.tx);
  const withdrawn = send(honestQReserve({ ledger, mode: 'withdraw', lock: { ...claim.next, index: claimedAt.at[0].lockPositions[0] }, addr: fresh().addr, fee: 100n }).tx);
  while (!ledger.reserveEpoch().waiting) miner.mine();
  for (let k = 0; k < 3; k++) miner.mine();
  miner.settle();
  assert.equal(ledger.ballotResult(1), 'up');
  assert.equal(taken.length, node.height);

  // The branch: a node given the chain's first `fork` blocks, then mining its own, with shares
  // of a miner of its own.
  const b = devNode();
  for (const block of taken.slice(0, fork)) {
    if (b.clock.ms < timeOf(block)) b.clock.ms = timeOf(block);
    const r = b.node.acceptBlock(block);
    assert.equal(r.ok, true, r.reason);
  }
  const carol = honestNodeMiner({ node: b.node, keys: walletKeys(), clock: b.clock });
  for (let k = 0; k < 5; k++) carol.mine();
  commitShares({ node: b.node, clock: b.clock, miner: carol, keys: walletKeys() }, 2);
  for (let k = 0; k < 5; k++) carol.mine();
  assert.notEqual(hex(headerId(b.node.block(fork + 1).header)), hex(headerId(node.block(fork + 1).header)));
  assert.equal(hex(headerId(b.node.block(fork).header)), hex(headerId(node.block(fork).header)));

  chain = {
    node, ledger, fork, branch: b.node,
    heights: { shares: shares.height, big: big.height, lock: locked.height, moreShares: moreShares.height, room, claim: claimedAt.height, withdraw: withdrawn.height },
    shareWires: shares.wires,
  };
  return chain;
}

// Everything a replay shows: its result (figures, height, tip, proof runs, status) and every
// getter.
const face = (r) => ({ result: r.result(), height: r.height, tip: r.tip, network: r.network, book: r.book, genesis: r.genesis, broken: r.broken });
// A replay (fresh, or from a dump) stepped to height h.
function readTo(network, fetch, h, from) {
  const r = from === undefined ? supplyReplay(network) : supplyReplay(network, { from });
  while (r.height < h) assert.equal(r.step(fetch), null, `block ${r.height + 1}`);
  return r;
}
// A fresh replay of a whole chain from genesis: what it shows, and the digest of its dump, at
// every height (memoized per node).
const refsOf = new Map();
function reference(node) {
  if (refsOf.has(node)) return refsOf.get(node);
  const r = supplyReplay(node.network);
  const refs = [{ face: face(r), dump: digest(r.dump()) }];
  for (let h = 1; h <= node.height; h++) {
    assert.equal(r.step(served(node)), null, `block ${h}`);
    refs.push({ face: face(r), dump: digest(r.dump()) });
  }
  refsOf.set(node, refs);
  return refs;
}

// A dump's parts: the head, and each section's bytes and span.
function split(d) {
  const cut = d.indexOf(0x0a);
  const head = JSON.parse(d.subarray(0, cut).toString('utf8'));
  const parts = {};
  const spans = { head: [0, cut + 1] };
  let at = cut + 1;
  for (const [name, bytes] of head.sections) {
    parts[name] = d.subarray(at, at + bytes);
    spans[name] = [at, at + bytes];
    at += bytes;
  }
  return { head, parts, spans };
}
// The decoded sections of a dump: { ledger, dag, payout, replay }.
const sectionsOf = (d) => Object.fromEntries(Object.entries(split(d).parts).map(([k, b]) => [k, decodeState(b)]));
// A dump made again with its sections' lengths and digests worked out anew: edit(values, head)
// changes the decoded sections or the head first; text(name, s) may change a section's text.
function forge(d, edit = () => {}, text = (name, s) => s) {
  const { head, parts } = split(d);
  const values = Object.fromEntries(Object.entries(parts).map(([k, b]) => [k, decodeState(b)]));
  const top = edit(values, head);
  const bodies = head.sections.map(([name]) => Buffer.from(text(name, encodeState(values[name]).toString('utf8')), 'utf8'));
  head.sections = head.sections.map(([name], i) => [name, bodies[i].length, digest(bodies[i])]);
  return Buffer.concat([Buffer.from(`${typeof top === 'string' ? top : JSON.stringify(head)}\n`, 'utf8'), ...bodies]);
}

test('a replay restored from its dump goes on exactly as the replay that made it: every figure and the dump alike at every later height, and a dump changes nothing', () => {
  const { node, fork, heights } = built();
  const fetch = served(node);
  const refs = reference(node);
  // A replay that is never dumped shows what the replay dumped at every height shows.
  const plain = supplyReplay(node.network);
  for (let h = 1; h <= node.height; h++) {
    assert.equal(plain.step(fetch), null);
    assert.deepEqual(face(plain), refs[h].face, `height ${h}`);
  }
  const at = [0, 1, heights.shares, heights.shares + 1, heights.big, heights.big + 1, heights.lock, heights.moreShares, heights.room, heights.claim, fork, heights.withdraw, node.height - 1];
  for (const h of at) {
    const a = readTo(node.network, fetch, h);
    const d = a.dump();
    assert.ok(a.dump().equals(d), 'two dumps of one state are the same bytes');
    const b = supplyReplay(node.network, { from: d });
    assert.deepEqual(face(b), face(a), `restored at ${h}`);
    for (let k = h + 1; k <= node.height; k++) {
      assert.deepEqual(b.step(fetch), a.step(fetch), `block ${k} from a dump at ${h}`);
      assert.deepEqual(face(b), face(a), `height ${k} from a dump at ${h}`);
      assert.deepEqual(face(a), refs[k].face);
      const da = a.dump();
      assert.ok(b.dump().equals(da), `the dumps at ${k} from a dump at ${h}`);
      assert.equal(digest(da), refs[k].dump);
    }
    // Past the tip both wait alike (the node throws on a height it does not hold).
    assert.deepEqual(b.step(fetch), a.step(fetch));
    assert.equal(b.step(fetch).reason, 'fetch_failed');
  }
});

test('a dump restored and dumped again is the same bytes, at every height of the chain', () => {
  const { node } = built();
  const fetch = served(node);
  const r = supplyReplay(node.network);
  for (let h = 0; h <= node.height; h++) {
    if (h > 0) assert.equal(r.step(fetch), null);
    const d = r.dump();
    const again = supplyReplay(node.network, { from: d });
    assert.ok(again.dump().equals(d), `height ${h}`);
    assert.deepEqual(face(again), face(r));
  }
});

test('a dump carries every part of the replay\'s own state, each as the chain gave it', () => {
  const { node, ledger, heights, shareWires } = built();
  const fetch = served(node);
  const alloc = supplyReplay(node.network).result().fields.circulating;
  const period = ledger.reserve.epochBlocks / RESERVE_PERIODS;
  const own = (h) => {
    const r = readTo(node.network, fetch, h);
    const s = sectionsOf(r.dump());
    return { r, f: r.result().fields, s, mine: s.replay };
  };
  // The head names the form, the version and the network.
  const d = readTo(node.network, fetch, 3).dump();
  const { head } = split(d);
  assert.deepEqual(Object.keys(head), ['magic', 'version', 'network', 'book', 'genesis', 'sections']);
  assert.deepEqual([head.magic, head.version, head.network, head.book, head.genesis], [SUPPLY_DUMP_MAGIC, SUPPLY_DUMP_VERSION, node.network.name, hex(node.network.book), hex(node.network.genesis.id)]);
  assert.deepEqual(head.sections.map((s) => s[0]), ['ledger', 'dag', 'payout', 'replay']);

  for (const h of [heights.big + 1, heights.lock, heights.room, heights.claim, node.height]) {
    const { r, f, s, mine } = own(h);
    assert.deepEqual(Object.keys(mine).sort(), ['accrued', 'before1', 'bonusEpoch', 'bonusRate', 'claimedBy', 'counted', 'due', 'heldBy', 'height', 'lockedShe', 'proofs', 'startsAfter', 'sum', 'tip'].sort());
    assert.equal(mine.height, h);
    assert.ok(mine.tip.equals(headerId(node.block(h).header)));
    // The running sums: the pot and hash bonus emitted, and every rho paid (the payout's own).
    assert.deepEqual([mine.sum.pot, mine.sum.hashBonus, mine.sum.paid], [f.potEmitted, f.hashBonusEmitted, s.payout.paid]);
    // The supply identity: circulating = paid - levies + minted + allocation.
    assert.equal(mine.sum.levy, mine.sum.paid + f.lockedReturnMinted + alloc - f.circulating);
    // The penalty still carried, by the height that releases it.
    const carried = [...mine.due.values()].reduce((a, b) => a + b, 0n);
    assert.equal(carried, f.potEmitted + f.hashBonusEmitted + f.lockedReturnMinted + alloc - f.circulating);
    assert.ok([...mine.due.keys()].every((k) => k > h));
    if (h > heights.big && h < heights.big + 100) assert.ok(mine.due.size > 0, `penalty parts due at ${h}`);
    // The hash bonus rate and its epoch, as the payout has them on an honest chain.
    assert.deepEqual([mine.bonusRate, mine.bonusEpoch], [s.payout.hashBonusRho, s.payout.epoch]);
    // The locked return accrued and the SHE in locks.
    assert.deepEqual([mine.accrued, mine.lockedShe], [f.lockedReturnAccrued, f.lockedShe]);
    // The shares counted: by each of the last SHARE_VALID_BLOCKS + 1 heights.
    const want = [];
    for (let k = Math.max(1, h - SHARE_VALID_BLOCKS); k <= h; k++) want.push(k);
    assert.deepEqual([...mine.counted.keys()], want);
    // The share the next block commits: the tip's own header.
    assert.ok(mine.before1.id.equals(mine.tip));
    assert.ok(mine.before1.work > 0n);
    assert.deepEqual([mine.proofs.checked, mine.proofs.unchecked], [r.result().proofsChecked, r.result().proofsUnchecked]);
  }
  // The shares a block committed are counted at its height, with the header share of the block before.
  const sh = own(heights.shares + 1).mine;
  const ids = sh.counted.get(heights.shares);
  for (const w of shareWires) assert.ok(ids.includes(hex(headerId(w.header))));
  assert.ok(ids.includes(hex(headerId(node.block(heights.shares - 1).header))));
  // The locks made start after their block: kept until the period before their start has ended.
  const lk = own(heights.lock).mine;
  assert.deepEqual([...lk.startsAfter.values()].map((row) => row[0]), [2n]);
  // Each ended period's room: at the end of the period the first lock claims, both locks held it.
  const rm = own(heights.room).mine;
  const rows = rm.heldBy.get(0);
  assert.equal(rows.length, Math.floor(heights.room / period));
  assert.equal(rows[rows.length - 1][0], 2n);
  // The claims naming each period: one, after the claim.
  const cl = own(heights.claim).mine;
  assert.equal(cl.claimedBy.get(0).reduce((n, row) => n + row[0], 0n), 1n);
  assert.equal(rm.claimedBy.size, 0);
});

test('a reorg: a replay restored from a dump at or below the fork and fed the branch gives the figures and the dump of a fresh replay of the branch', () => {
  const { node, fork, branch } = built();
  const fetchB = served(branch);
  const refsB = reference(branch);
  for (const h of [0, fork - 3, fork]) {
    const d = readTo(node.network, served(node), h).dump();
    if (h === fork) {
      const { replay } = sectionsOf(d);
      assert.ok(replay.due.size > 0 && replay.heldBy.size > 0 && replay.claimedBy.size > 0 && replay.counted.size > 0, 'the dump at the fork holds penalties, Reserve rows and counted shares');
    }
    const b = supplyReplay(branch.network, { from: d });
    assert.equal(replayHolds(b, branch.height, fetchB), true);
    assert.deepEqual(face(b), refsB[h].face);
    for (let k = h + 1; k <= branch.height; k++) {
      assert.equal(b.step(fetchB), null, `block ${k}`);
      assert.deepEqual(face(b), refsB[k].face, `height ${k} from a dump at ${h}`);
      assert.equal(digest(b.dump()), refsB[k].dump, `dump at ${k} from a dump at ${h}`);
    }
  }
  // A dump above the fork is of the chain the reorg left: the branch does not hold it.
  const above = supplyReplay(node.network, { from: readTo(node.network, served(node), fork + 1).dump() });
  assert.equal(replayHolds(above, branch.height, fetchB), false);
});

test('refused, each by its code: another network, another form or version, a dump cut short or with bytes after it, a changed byte in any section, and a re-sealed dump with a field left out, added or out of form', () => {
  const { node, heights } = built();
  const net = node.network;
  const d = readTo(net, served(node), heights.claim).dump();
  const restore = (bytes, network = net) => supplyReplay(network, { from: bytes });
  assert.deepEqual(SUPPLY_DUMP_REFUSALS, ['form', 'magic', 'version', 'network', 'length', 'digest', 'broken'].map((c) => `qr_supply_dump_${c}`));
  // The forger is canonical: made again with nothing changed, it is the dump itself.
  assert.ok(forge(d).equals(d));
  assert.ok(restore(forge(d)).dump().equals(d));
  // Not bytes (null, as no option, is no dump: a replay from genesis).
  for (const bad of ['dump', 0, {}, [...d], d.toString('utf8')]) assert.throws(() => restore(bad), refused('form'));
  assert.equal(restore(null).height, 0);
  // Another network: by name and book, or a head naming another.
  const other = { ...net, name: 'shear-other', book: bookId('shear-other', net.genesis.id) };
  assert.throws(() => restore(d, other), refused('network'));
  assert.throws(() => restore(d, { ...net, book: bookId('shear-other', net.genesis.id) }), refused('network'));
  assert.throws(() => restore(forge(d, (v, head) => { head.network = 'shear-other'; })), refused('network'));
  assert.throws(() => restore(forge(d, (v, head) => { head.book = '00'.repeat(48); })), refused('network'));
  assert.throws(() => restore(forge(d, (v, head) => { head.genesis = '00'.repeat(48); })), refused('network'));
  // Another form or version.
  assert.throws(() => restore(forge(d, (v, head) => { head.magic = 'shear-supply-other'; })), refused('magic'));
  for (const version of [SUPPLY_DUMP_VERSION + 1, 0, String(SUPPLY_DUMP_VERSION), null]) {
    assert.throws(() => restore(forge(d, (v, head) => { head.version = version; })), refused('version'), String(version));
  }
  // Cut short anywhere, or with bytes after it.
  const { spans } = split(d);
  const cut = spans.head[1] - 1;
  const lengths = [0, 1, cut - 1, cut, cut + 1, d.length - 1];
  for (const [name, [from, to]] of Object.entries(spans)) lengths.push(from, Math.floor((from + to) / 2), to - 1);
  for (const n of lengths) assert.throws(() => restore(d.subarray(0, n)), refused(n <= cut ? 'form' : 'length'), `cut to ${n}`);
  assert.throws(() => restore(Buffer.concat([d, Buffer.from([0])])), refused('length'));
  assert.throws(() => restore(Buffer.concat([d, Buffer.from('\n')])), refused('length'));
  assert.throws(() => restore(Buffer.concat([d, d])), refused('length'));
  // A changed byte: anywhere in the head, and at the start, middle and end of each section.
  for (let i = spans.head[0]; i < spans.head[1]; i++) {
    const x = Buffer.from(d);
    x[i] ^= 1;
    assert.throws(() => restore(x), ANY_REFUSAL, `head byte ${i}`);
  }
  for (const name of ['ledger', 'dag', 'payout', 'replay']) {
    const [from, to] = spans[name];
    for (const i of [from, from + 1, Math.floor((from + to) / 2), to - 2, to - 1]) {
      const x = Buffer.from(d);
      x[i] ^= 1;
      assert.throws(() => restore(x), refused('digest'), `${name} byte ${i}`);
    }
  }
  // Re-sealed with every length and digest right: a field of any section left out, or one more,
  // is refused, never filled in.
  const values = sectionsOf(d);
  for (const name of ['ledger', 'dag', 'payout', 'replay']) {
    for (const key of Object.keys(values[name])) {
      assert.throws(() => restore(forge(d, (v) => { delete v[name][key]; })), refused('form'), `${name}.${key} left out`);
    }
    assert.throws(() => restore(forge(d, (v) => { v[name].extra = 0n; })), refused('form'), `${name} with a field more`);
    assert.throws(() => restore(forge(d, (v) => { v[name] = [v[name]]; })), refused('form'), `${name} not a record`);
  }
  // Fields out of form in the replay's own state.
  const bad = {
    height: (r) => { r.height += 1; },
    'height as text': (r) => { r.height = String(r.height); },
    tip: (r) => { r.tip = Buffer.alloc(r.tip.length); },
    'sum left short': (r) => { delete r.sum.levy; },
    'sum below 0': (r) => { r.sum.pot = -1n; },
    'sum as a number': (r) => { r.sum.paid = Number(r.sum.paid); },
    'due at a past height': (r) => { r.due.set(r.height, 1n); },
    'due of 0': (r) => { r.due.set(r.height + 500, 0n); },
    'due out of order': (r) => { r.due = new Map([...r.due].reverse()); },
    'bonusRate as a number': (r) => { r.bonusRate = Number(r.bonusRate); },
    'bonusEpoch as text': (r) => { r.bonusEpoch = String(r.bonusEpoch); },
    'startsAfter row short': (r) => { r.startsAfter.set(999, [1n]); },
    'heldBy row of text': (r) => { r.heldBy.set(0, [['1', '0']]); },
    'claimedBy past its periods': (r) => { r.claimedBy.set(0, Array.from({ length: RESERVE_PERIODS + 1 }, () => [0n, 0n])); },
    'accrued below 0': (r) => { r.accrued = -1n; },
    'lockedShe missing': (r) => { delete r.lockedShe; },
    'counted at an old height': (r) => { r.counted.set(r.height - SHARE_VALID_BLOCKS - 1, []); },
    'counted twice': (r) => { const [[k0, ids]] = r.counted; const last = [...r.counted.keys()].pop(); r.counted.set(last, [...r.counted.get(last), ids[0]].sort()); assert.ok(k0 !== last); },
    'counted out of order': (r) => { const last = [...r.counted.keys()].pop(); r.counted.set(last, ['ff'.repeat(r.tip.length), '00'.repeat(r.tip.length)]); },
    'counted not hex': (r) => { const last = [...r.counted.keys()].pop(); r.counted.set(last, ['zz']); },
    'before1 of another block': (r) => { r.before1 = { ...r.before1, id: Buffer.alloc(r.tip.length) }; },
    'before1 none': (r) => { r.before1 = null; },
    'proofs overlapping': (r) => { r.proofs.unchecked = [[1, 1]]; },
    'proofs short': (r) => { r.proofs.checked = [[1, r.height - 1]]; },
    'proofs with a field more': (r) => { r.proofs.more = []; },
  };
  for (const [what, edit] of Object.entries(bad)) {
    assert.throws(() => restore(forge(d, (v) => edit(v.replay))), refused('form'), what);
  }
  // (The same ids in their order are of the form: the order alone was refused.)
  const inOrder = (r) => { const last = [...r.counted.keys()].pop(); r.counted.set(last, ['00'.repeat(r.tip.length), 'ff'.repeat(r.tip.length)]); };
  assert.equal(restore(forge(d, (v) => inOrder(v.replay))).height, heights.claim);
  // A part's own state out of form (its load refuses it).
  assert.throws(() => restore(forge(d, (v) => { v.ledger.height = -1; })), refused('form'));
  assert.throws(() => restore(forge(d, (v) => { v.dag.blocks = []; })), refused('form'));
  assert.throws(() => restore(forge(d, (v) => { v.payout.paid = 1; })), refused('form'));
  // Text that is not the one form of its value: a number with a leading zero, a head with a space.
  assert.throws(() => restore(forge(d, () => {}, (name, s) => (name === 'replay' ? s.replace('{"$n":"', '{"$n":"0') : s))), refused('form'));
  assert.throws(() => restore(forge(d, () => {}, (name, s) => (name === 'dag' ? s.replace('{"$b":"', '{"$b":"0') : s))), refused('form'));
  assert.throws(() => restore(forge(d, () => {}, (name, s) => (name === 'ledger' ? `${s} ` : s))), refused('form'));
  assert.throws(() => restore(forge(d, (v, head) => JSON.stringify(head, null, 0).replace('{', '{ '))), refused('form'));
  assert.throws(() => restore(forge(d, (v, head) => JSON.stringify({ ...head, extra: 1 }))), refused('form'));
  assert.throws(() => restore(forge(d, (v, head) => JSON.stringify({ ...head, sections: head.sections.slice(1) }))), refused('form'));
  // A replay a broken rule ended is not dumped: it is never gone on with.
  const broken = readTo(net, served(node), 5);
  const header = Buffer.from(node.block(6).header);
  // (A byte of the body root: no coinbase is under that header. A byte of the nonce gives
  // another header that can show the work too, where the work asked is small.)
  header[52] ^= 1;
  assert.equal(broken.step((h) => (h === 6 ? { ...node.block(6), header } : node.block(h))).status, 'mismatch');
  assert.throws(() => broken.dump(), refused('broken'));
});

test('a restored replay shares nothing with the replay that made it or the dump: feeding one moves neither of the others', () => {
  const { node, heights } = built();
  const fetch = served(node);
  const a = readTo(node.network, fetch, heights.claim);
  const d = a.dump();
  const kept = Buffer.from(d);
  const was = face(a);
  const b = supplyReplay(node.network, { from: d });
  const c = supplyReplay(node.network, { from: d });
  for (let k = 0; k < 12; k++) assert.equal(b.step(fetch), null);
  assert.ok(a.dump().equals(kept), 'feeding the restored replay moves not the one that made it');
  assert.deepEqual(face(a), was);
  assert.ok(d.equals(kept), 'nor the dump');
  assert.ok(c.dump().equals(kept), 'nor another restored from the same dump');
  const bWas = b.dump();
  for (let k = 0; k < 20; k++) assert.equal(a.step(fetch), null);
  assert.ok(b.dump().equals(bWas), 'feeding the one that made it moves not the restored one');
  assert.ok(c.dump().equals(kept));
  // The dump's bytes written over after the restore: the replay holds nothing of them.
  const e = supplyReplay(node.network, { from: d });
  d.fill(0);
  assert.ok(e.dump().equals(kept));
  // What a replay hands out (its result, a dump) is a copy: changing it moves nothing.
  const shown = e.result();
  shown.fields.circulating += 1n;
  shown.proofsChecked.push([0, 0]);
  e.dump().fill(0);
  assert.ok(e.dump().equals(kept));
});

test('the dump of a fresh replay at genesis restores, and the two go on alike', () => {
  const { node, clock } = devNode();
  const miner = honestNodeMiner({ node, keys: walletKeys(), clock });
  for (let i = 0; i < 12; i++) miner.mine();
  const a = supplyReplay(node.network);
  const d = a.dump();
  const b = supplyReplay(node.network, { from: d });
  assert.deepEqual(face(b), face(a));
  assert.deepEqual([b.height, b.tip, b.result().status], [0, hex(node.network.genesis.id), 'verified']);
  const { replay } = sectionsOf(d);
  assert.deepEqual([replay.height, replay.before1, replay.due.size, replay.counted.size], [0, null, 0, 0]);
  for (let h = 1; h <= node.height; h++) {
    assert.equal(b.step(served(node)), null);
    assert.equal(a.step(served(node)), null);
    assert.deepEqual(face(b), face(a));
    assert.ok(b.dump().equals(a.dump()));
  }
  assert.equal(b.result().status, 'verified');
});

test('attack: a block that commits again a share counted before the dump is refused by the restored replay as by the one that made it (share_repeat)', () => {
  const { node, heights, shareWires } = built();
  const fetch = served(node);
  const k = heights.shares;
  const a = readTo(node.network, fetch, k + 1);
  const b = supplyReplay(node.network, { from: a.dump() });
  // The honest block after, with one share the block at k committed: one field broken.
  const again = attackServed(node.block(k + 2), 'shares', (list) => [...list, shareWires[0]]);
  const at = (h) => (h === k + 2 ? again : node.block(h));
  const ra = a.step(at);
  assert.deepEqual([ra.status, ra.at, ra.check], ['mismatch', k + 2, 'share_repeat']);
  assert.deepEqual(b.step(at), ra);
});

test('a dump is bounded: its size at heights of the test chain', (t) => {
  const { node, fork } = built();
  const fetch = served(node);
  const r = supplyReplay(node.network);
  const sizes = [];
  for (const h of [0, 100, fork, node.height]) {
    while (r.height < h) r.step(fetch);
    const d = r.dump();
    const { head } = split(d);
    sizes.push({ h, bytes: d.length, sections: Object.fromEntries(head.sections.map(([name, n]) => [name, n])) });
    assert.ok(d.length < 4 * 1024 * 1024, `${d.length} bytes at ${h}`);
  }
  t.diagnostic(`dump sizes: ${JSON.stringify(sizes)}`);
});
