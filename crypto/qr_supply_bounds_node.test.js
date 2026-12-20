// The Public Supply Audit lets its ledger go when it is done, and the tool checks in bounded
// steps (Owner ruling C-1005, SY-28 A item 8). A node's audit keeps its replay (a ledger, share
// DAG and payout of its own) only while it is stopped on a budget, to go on at the next call;
// once it reached the tip, or a broken rule ended it, the node keeps the result alone, and a
// call at that tip gives it with no block read. The tool (auditSupply) steps its replay with the
// same time and memory budgets and hands the replay back with a pending result, to go on from
// there. Figures are compared, never whole results (they hold the proof runs).
import test from 'node:test';
import assert from 'node:assert/strict';
import { auditSupply, replaySupply, supplyReplay, SUPPLY_FIELDS } from './qr/supply.js';
import { walletKeys, devNode, honestNodeMiner, devShareHash, attackServed } from './qr/dev_kit.js';
import { headerId, decodeHeader, pruneProofs, pruneDelivery } from './qr/block.js';
import { ASERT_HALFLIFE_MS } from './qr/difficulty.js';
import { blockWork } from './qr/share_dag.js';

// A short chain of honest blocks, mined by the kit's miner.
function chainOf(blocks) {
  const { node, clock } = devNode();
  const miner = honestNodeMiner({ node, keys: walletKeys(), clock });
  for (let i = 0; i < blocks; i++) miner.mine();
  return { node, miner };
}

// Count the blocks the audit reads: it reads them through node.block. `swap` ({ height, block })
// serves another block at one height (a block that is not the one the chain holds).
function counted(node) {
  const real = node.block.bind(node);
  const c = { reads: 0, swap: null };
  node.block = (h) => {
    c.reads += 1;
    const b = real(h);
    return c.swap && h === c.swap.height ? c.swap.block() : b;
  };
  c.real = real;
  c.restore = () => delete node.block;
  return c;
}

// The blocks a node serves, read as the node reads them (QNode.block): a height it does not hold
// throws (qr_node_height), as a real store or server may, never a quiet null.
const served = (node) => (h) => node.block(h);
const tipOf = (n) => Buffer.from(n.node.tip.id).toString('hex');
const sameFigures = (a, b, why) => {
  assert.deepEqual([a.height, a.tip], [b.height, b.tip], why);
  for (const k of SUPPLY_FIELDS) assert.equal(a[k], b[k], `${why}: ${k}`);
};

test('an audit that reaches the tip lets its replay go and keeps its result: the same tip gives it with no block read, a new tip is replayed from genesis', async () => {
  const { node, miner } = chainOf(12);
  assert.equal(node.supplyReplayKept, false, 'no replay before any audit');
  const first = await node.supplyAudit();
  assert.deepEqual([first.status, first.height], ['verified', 12]);
  assert.equal(node.supplyReplayKept, false, 'the replay is let go once it reached the tip');
  const c = counted(node);
  try {
    const again = await node.supplyAudit();
    assert.equal(again.status, 'verified');
    sameFigures(again, first, 'the kept result');
    assert.deepEqual([again.proofsChecked, again.proofsUnchecked], [[[1, 12]], []]);
    assert.equal(c.reads, 0, 'no block read at a tip whose result is kept');
    // The kept result is the node's: what a caller does to one copy is not in the next.
    again.proofsChecked.push([99, 99]);
    again.circulating += 1n;
    const third = await node.supplyAudit();
    sameFigures(third, first, 'a copy each time');
    assert.deepEqual(third.proofsChecked, [[1, 12]]);
    // More blocks: a new replay from genesis, to the new figures.
    for (let i = 0; i < 3; i++) miner.mine();
    c.reads = 0;
    // (One slice, no yield: every block read once.)
    const next = await node.supplyAudit({ sliceMs: 60_000 });
    assert.deepEqual([next.status, next.height, c.reads], ['verified', 15, 15], 'replayed from genesis');
    assert.equal(node.supplyReplayKept, false);
    const fresh = replaySupply({ network: node.network, fetch: c.real, height: 15 });
    sameFigures(next, { height: fresh.height, tip: fresh.tip, ...fresh.fields }, 'the new figures');
    assert.notEqual(next.potEmitted, first.potEmitted);
  } finally {
    c.restore();
  }
});

test('an audit a broken rule ended lets its replay go and keeps the mismatch for that tip; the next tip is replayed again', async () => {
  const { node, miner } = chainOf(10);
  const c = counted(node);
  try {
    // Block 5 of a second honest chain, mined by other keys: it does not build on this chain's
    // block 4, so the replay stops at 5, every time, on the same rule.
    const other = chainOf(5).node;
    c.swap = { height: 5, block: () => other.block(5) };
    const bad = await node.supplyAudit();
    assert.deepEqual([bad.status, bad.at, bad.height, bad.check, bad.tip], ['mismatch', 5, 4, 'block:block_prev', headerId(c.real(4).header).toString('hex')]);
    assert.equal(node.supplyReplayKept, false, 'a replay a broken rule ended is let go');
    c.reads = 0;
    const again = await node.supplyAudit();
    assert.deepEqual([again.status, again.at, again.check, again.height, again.tip], [bad.status, bad.at, bad.check, bad.height, bad.tip]);
    assert.equal(c.reads, 0, 'the kept result, no block read');
    // The chain moves on: a new replay, from genesis, over the blocks the node serves now.
    c.swap = null;
    miner.mine();
    c.reads = 0;
    const moved = await node.supplyAudit({ sliceMs: 60_000 });
    assert.deepEqual([moved.status, moved.height, c.reads], ['verified', 11, 11]);
  } finally {
    c.restore();
  }
});

test('a reorg to another block at the same height is a new tip: the result kept for the old tip is not given, the branch is replayed from genesis to its own tip', async () => {
  // Two nodes of one chain, each with its own miner. give(to, m) offers a mined block with the
  // clock at its time or later.
  const a = devNode();
  const b = devNode();
  const aMiner = honestNodeMiner({ node: a.node, keys: walletKeys(), clock: a.clock });
  const bMiner = honestNodeMiner({ node: b.node, keys: walletKeys(), clock: b.clock });
  const timeOf = (m) => decodeHeader(m.block.header).timeMs;
  const give = (to, m) => {
    if (to.clock.ms < timeOf(m)) to.clock.ms = timeOf(m);
    return to.node.acceptBlock(m.block);
  };
  const idOf = (m) => headerId(m.block.header).toString('hex');
  for (let i = 0; i < 3; i++) assert.equal(give(b, aMiner.mine()).ok, true);
  const fork = a.node.height;
  // a: two blocks, the first four hours late, so they carry less work than b's two on time.
  const late = [aMiner.mine({ timeMs: a.node.tip.timeMs + 2n * ASERT_HALFLIFE_MS + 90_000n })];
  late.push(aMiner.mine());
  const onTime = [bMiner.mine(), bMiner.mine()];
  const work = (ms) => ms.reduce((sum, m) => sum + blockWork(decodeHeader(m.block.header).bits), 0n);
  assert.ok(work(onTime) > work(late));
  const first = await a.node.supplyAudit();
  assert.deepEqual([first.status, first.height, first.tip], ['verified', fork + 2, idOf(late[1])]);
  assert.equal(tipOf(a), idOf(late[1]));
  // a goes over to b's branch: the same height, another tip.
  for (const m of onTime) assert.equal(give(a, m).ok, true);
  assert.deepEqual([a.node.height, tipOf(a)], [fork + 2, idOf(onTime[1])]);
  const c = counted(a.node);
  try {
    // (One slice, no yield: every block read once.)
    const next = await a.node.supplyAudit({ sliceMs: 60_000 });
    assert.deepEqual([next.status, next.height, next.tip, c.reads], ['verified', fork + 2, idOf(onTime[1]), fork + 2], 'the branch replayed from genesis, not the kept result');
    assert.equal(a.node.supplyReplayKept, false);
    const fresh = replaySupply({ network: a.node.network, fetch: c.real, height: fork + 2 });
    sameFigures(next, { height: fresh.height, tip: fresh.tip, ...fresh.fields }, 'the branch figures');
    // The figures b, which only ever held the branch, gives for its own chain.
    sameFigures(next, await b.node.supplyAudit(), 'the figures of the node on the branch');
    // And that result is kept for the new tip: no block read.
    c.reads = 0;
    const again = await a.node.supplyAudit();
    sameFigures(again, next, 'the result kept for the new tip');
    assert.equal(c.reads, 0);
  } finally {
    c.restore();
  }
});

test('an audit stopped by a budget keeps its replay, and the next call goes on from there and finishes, then lets it go', async () => {
  const { node } = chainOf(12);
  const slow = await node.supplyAudit({ sliceMs: 0, budgetMs: 0 });
  assert.deepEqual([slow.status, slow.reason, slow.height], ['pending', 'time_budget', 1]);
  assert.equal(node.supplyReplayKept, true, 'kept for the next call');
  let heap = 0;
  const full = await node.supplyAudit({ sliceMs: 0, memoryBytes: 0, memory: () => (heap += 1) });
  assert.deepEqual([full.status, full.reason, full.height], ['pending', 'memory_budget', 2]);
  assert.equal(node.supplyReplayKept, true);
  const c = counted(node);
  try {
    // One slice, no yield: one read to see the chain still holds block 2, then blocks 3 to 12.
    const done = await node.supplyAudit({ sliceMs: 60_000 });
    assert.deepEqual([done.status, done.height], ['verified', 12]);
    assert.equal(c.reads, 11, 'went on from block 2, not from genesis');
    assert.equal(node.supplyReplayKept, false, 'let go once it reached the tip');
    const fresh = replaySupply({ network: node.network, fetch: c.real, height: 12 });
    sameFigures(done, { height: fresh.height, tip: fresh.tip, ...fresh.fields }, 'the same figures as one replay');
  } finally {
    c.restore();
  }
});

test('the tool checks in bounded steps: past its time budget it is pending with the replay, and the replay passed back goes on to the figures of one unbounded call', async () => {
  const { node } = chainOf(12);
  const pub = await node.supplyAudit();
  const whole = auditSupply({ network: node.network, fetch: served(node), published: pub });
  assert.deepEqual([whole.status, whole.difference, 'replay' in whole], ['verified', 0n, false]);
  const first = auditSupply({ network: node.network, fetch: served(node), published: pub, budgetMs: 0 });
  assert.deepEqual([first.status, first.reason, first.height, first.difference], ['pending', 'time_budget', 1, null]);
  assert.equal(typeof first.replay?.step, 'function', 'the replay itself, to go on');
  assert.equal(first.replay.height, 1);
  const last = auditSupply({ network: node.network, fetch: served(node), published: pub, replay: first.replay });
  assert.deepEqual([last.status, last.difference, 'replay' in last], ['verified', 0n, false]);
  sameFigures(last, whole, 'went on to the same figures');
  assert.deepEqual([last.proofsChecked, last.proofsUnchecked], [[[1, 12]], []]);
  // A budget of 0 ms steps one block a call: twelve calls to the published height.
  let out = auditSupply({ network: node.network, fetch: served(node), published: pub, budgetMs: 0 });
  let calls = 1;
  while (out.status === 'pending') {
    assert.equal(out.reason, 'time_budget');
    assert.equal(out.height, calls);
    out = auditSupply({ network: node.network, fetch: served(node), published: pub, budgetMs: 0, replay: out.replay });
    calls += 1;
  }
  assert.deepEqual([out.status, calls], ['verified', 12]);
  sameFigures(out, whole, 'stepped');
});

test('the tool keeps to its clock and its memory budget: pending at the height reached, by a fixed reason', async () => {
  const { node } = chainOf(12);
  const pub = await node.supplyAudit();
  // A clock that moves 10 ms a reading, and a budget of 35 ms: three blocks, then pending.
  let ms = 0;
  const timed = auditSupply({ network: node.network, fetch: served(node), published: pub, budgetMs: 35, now: () => (ms += 10) });
  assert.deepEqual([timed.status, timed.reason, timed.height], ['pending', 'time_budget', 4]);
  // At the budget exactly, it stops: 30 ms of a 30 ms budget, three blocks.
  ms = 0;
  const edge = auditSupply({ network: node.network, fetch: served(node), published: pub, budgetMs: 30, now: () => (ms += 10) });
  assert.deepEqual([edge.status, edge.reason, edge.height], ['pending', 'time_budget', 3]);
  let heap = 0;
  const full = auditSupply({ network: node.network, fetch: served(node), published: pub, memoryBytes: 1, memory: () => (heap += 1) });
  assert.deepEqual([full.status, full.reason, full.height], ['pending', 'memory_budget', 2]);
  const done = auditSupply({ network: node.network, fetch: served(node), published: pub, replay: full.replay });
  assert.equal(done.status, 'verified');
  sameFigures(done, pub, 'the published figures');
  // A replay already past the published height is no use for those figures: a new one starts, and
  // the replay passed in is left where it was.
  const at3 = replaySupply({ network: node.network, fetch: served(node), height: 3 });
  const back = auditSupply({ network: node.network, fetch: served(node), published: { ...pub, height: 3, tip: at3.tip, ...at3.fields }, replay: timed.replay });
  assert.deepEqual([back.status, back.height, timed.replay.height], ['verified', 3, 4]);
  assert.throws(() => auditSupply({ network: node.network, fetch: served(node), published: pub, replay: {} }), /qr_supply/);
});

test('a refusal that is no verdict on a block (the replay could not make a hash) leaves the audit pending, kept for no tip: once the hash works it goes on and verifies', async () => {
  const fault = { hash: false };
  const shareHash = (header) => {
    if (fault.hash) throw new Error('no hash');
    return devShareHash(header);
  };
  const { node, clock } = devNode({ shareHash });
  const miner = honestNodeMiner({ node, keys: walletKeys(), clock });
  for (let i = 0; i < 6; i++) miner.mine();
  const pub = await node.supplyAudit();
  assert.equal(pub.status, 'verified');
  // A new tip, so the node replays again; its own hash fails meanwhile.
  miner.mine();
  fault.hash = true;
  const off = await node.supplyAudit();
  assert.deepEqual([off.status, off.reason, off.height, 'at' in off, 'check' in off], ['pending', 'no_verdict', 0, false, false]);
  assert.equal(node.supplyReplayKept, true, 'the replay is kept where it stopped, to go on');
  // The tool gives no verdict either, and hands back its replay where it was, to go on from there.
  const tool = auditSupply({ network: node.network, fetch: served(node), published: pub });
  assert.deepEqual([tool.status, tool.reason, tool.height, tool.replay?.height], ['pending', 'no_verdict', 0, 0]);
  // Published, a pending audit gives the fixed reason alone: which refusal it was would tell this
  // node's hasher and verifier health and its clock. Only the replay's own step names it.
  const shownKeys = ['network', 'book', 'genesis', 'status', 'height', 'tip', ...SUPPLY_FIELDS, 'proofsChecked', 'proofsUnchecked', 'reason'];
  assert.deepEqual(['refused' in off, 'refused' in tool], [false, false]);
  assert.deepEqual(Object.keys(off).filter((k) => !shownKeys.includes(k)), []);
  assert.deepEqual(Object.keys(tool).filter((k) => ![...shownKeys, 'difference', 'replay'].includes(k)), []);
  assert.match(replaySupply({ network: node.network, fetch: served(node), height: 1 }).refused, /pow_error$/);
  fault.hash = false;
  const on = await node.supplyAudit();
  assert.deepEqual([on.status, on.height, on.tip], ['verified', node.height, tipOf({ node })]);
  sameFigures(on, { ...replaySupply({ network: node.network, fetch: served(node), height: node.height }), ...replaySupply({ network: node.network, fetch: served(node), height: node.height }).fields }, 'the figures of a fresh replay');
  assert.equal(auditSupply({ network: node.network, fetch: served(node), published: pub }).status, 'verified');
  // Mid-chain: the tool stepped to block 3, and its hash fails on block 4: pending there with the
  // same replay. Once the hash works, that replay passed back goes on from block 3.
  let out = auditSupply({ network: node.network, fetch: served(node), published: pub, budgetMs: 0 });
  while (out.replay.height < 3) out = auditSupply({ network: node.network, fetch: served(node), published: pub, budgetMs: 0, replay: out.replay });
  const kept = out.replay;
  fault.hash = true;
  const stuck = auditSupply({ network: node.network, fetch: served(node), published: pub, replay: kept });
  assert.deepEqual([stuck.status, stuck.reason, stuck.height, stuck.replay === kept, 'refused' in stuck], ['pending', 'no_verdict', 3, true, false]);
  fault.hash = false;
  const c = counted(node);
  try {
    const done = auditSupply({ network: node.network, fetch: served(node), published: pub, replay: stuck.replay });
    assert.deepEqual([done.status, done.height, c.reads], ['verified', pub.height, 1 + pub.height - 3], 'went on from block 3');
    sameFigures(done, pub, 'the published figures');
  } finally {
    c.restore();
  }
});

test('a replay handed back to the tool after the chain went over to another branch at the height it reached starts again from genesis: the honest branch is no mismatch', async () => {
  const a = devNode();
  const b = devNode();
  const aMiner = honestNodeMiner({ node: a.node, keys: walletKeys(), clock: a.clock });
  const bMiner = honestNodeMiner({ node: b.node, keys: walletKeys(), clock: b.clock });
  const timeOf = (m) => decodeHeader(m.block.header).timeMs;
  const give = (to, m) => {
    if (to.clock.ms < timeOf(m)) to.clock.ms = timeOf(m);
    return to.node.acceptBlock(m.block);
  };
  for (let i = 0; i < 3; i++) assert.equal(give(b, aMiner.mine()).ok, true);
  const fork = a.node.height;
  // a: three blocks, the first four hours late; b: three on time, more work.
  const late = [aMiner.mine({ timeMs: a.node.tip.timeMs + 2n * ASERT_HALFLIFE_MS + 90_000n }), aMiner.mine(), aMiner.mine()];
  const onTime = [bMiner.mine(), bMiner.mine(), bMiner.mine()];
  const work = (ms) => ms.reduce((sum, m) => sum + blockWork(decodeHeader(m.block.header).bits), 0n);
  assert.ok(work(onTime) > work(late));
  // The tool steps a's chain a block a call, and stops on the late branch.
  const pubA = await a.node.supplyAudit();
  let out = auditSupply({ network: a.node.network, fetch: served(a.node), published: pubA, budgetMs: 0 });
  while (out.replay.height < fork + 1) out = auditSupply({ network: a.node.network, fetch: served(a.node), published: pubA, budgetMs: 0, replay: out.replay });
  assert.deepEqual([out.status, out.height, out.tip], ['pending', fork + 1, headerId(late[0].block.header).toString('hex')]);
  // a goes over to b's branch; the tool goes on with what it holds, against the new figures.
  for (const m of onTime) assert.equal(give(a, m).ok, true);
  assert.equal(tipOf(a), headerId(onTime[2].block.header).toString('hex'));
  const pubB = await a.node.supplyAudit();
  assert.equal(pubB.status, 'verified');
  out = auditSupply({ network: a.node.network, fetch: served(a.node), published: pubB, replay: out.replay });
  assert.deepEqual([out.status, out.height, out.tip], ['verified', fork + 3, pubB.tip]);
  sameFigures(out, pubB, 'the branch figures');
  // A replay of another network (another genesis) is no replay for this one: refused.
  const net = a.node.network;
  const theirs = supplyReplay({ ...net, genesis: { ...net.genesis, id: Buffer.alloc(48, 7) } });
  assert.throws(() => auditSupply({ network: net, fetch: served(a.node), published: pubB, replay: theirs }), /qr_supply/);
});

// Node a of a chain `fork` blocks long goes on with `lates` honest blocks, the first four hours
// late; node b, on the same first blocks, with `onTimes` honest blocks on time, more work in all.
// give(to, m) offers a mined block with the clock at its time or later.
function twoBranches(lates, onTimes) {
  const a = devNode();
  const b = devNode();
  const aMiner = honestNodeMiner({ node: a.node, keys: walletKeys(), clock: a.clock });
  const bMiner = honestNodeMiner({ node: b.node, keys: walletKeys(), clock: b.clock });
  const timeOf = (m) => decodeHeader(m.block.header).timeMs;
  const give = (to, m) => {
    if (to.clock.ms < timeOf(m)) to.clock.ms = timeOf(m);
    return to.node.acceptBlock(m.block);
  };
  for (let i = 0; i < 3; i++) assert.equal(give(b, aMiner.mine()).ok, true);
  const fork = a.node.height;
  const late = [aMiner.mine({ timeMs: a.node.tip.timeMs + 2n * ASERT_HALFLIFE_MS + 90_000n })];
  while (late.length < lates) late.push(aMiner.mine());
  const onTime = Array.from({ length: onTimes }, () => bMiner.mine());
  const work = (ms) => ms.reduce((sum, m) => sum + blockWork(decodeHeader(m.block.header).bits), 0n);
  assert.ok(work(onTime) > work(late), 'the on-time branch has more work');
  const idOf = (m) => headerId(m.block.header).toString('hex');
  return { a, b, give, fork, late, onTime, idOf };
}

test('a replay handed back to the tool after the chain went over to a heavier branch with fewer blocks than it reached starts again: no throw, verified at the branch tip', async () => {
  const { a, give, fork, late, onTime, idOf } = twoBranches(4, 2);
  const pubA = await a.node.supplyAudit();
  assert.equal(pubA.height, fork + 4);
  let out = auditSupply({ network: a.node.network, fetch: served(a.node), published: pubA, budgetMs: 0 });
  while (out.replay.height < fork + 3) out = auditSupply({ network: a.node.network, fetch: served(a.node), published: pubA, budgetMs: 0, replay: out.replay });
  assert.deepEqual([out.status, out.height, out.tip], ['pending', fork + 3, idOf(late[2])]);
  // a goes over to b's branch: more work, two blocks fewer than the replay reached.
  for (const m of onTime) assert.equal(give(a, m).ok, true);
  assert.deepEqual([a.node.height, tipOf(a)], [fork + 2, idOf(onTime[1])]);
  const pubB = await a.node.supplyAudit();
  assert.deepEqual([pubB.status, pubB.height], ['verified', fork + 2]);
  // The node's own audit started again; the tool does the same with the replay it holds.
  let again;
  assert.doesNotThrow(() => (again = auditSupply({ network: a.node.network, fetch: served(a.node), published: pubB, replay: out.replay })));
  assert.deepEqual([again.status, again.height, again.tip], ['verified', fork + 2, pubB.tip]);
  sameFigures(again, pubB, 'the branch figures');
  // The same through QNode.block itself, which throws past the tip: a replay above the published
  // height is no use for these figures, and starts again before any block is read.
  const strict = auditSupply({ network: a.node.network, fetch: (h) => a.node.block(h), published: pubB, replay: out.replay });
  assert.deepEqual([strict.status, strict.height, strict.tip], ['verified', fork + 2, pubB.tip]);
  // A replay past the published height on the chain served (figures older than the replay, of
  // the same branch) is no use for them either: a new one starts.
  let ahead = auditSupply({ network: a.node.network, fetch: served(a.node), published: pubB, budgetMs: 0 });
  while (ahead.replay.height < fork + 1) ahead = auditSupply({ network: a.node.network, fetch: served(a.node), published: pubB, budgetMs: 0, replay: ahead.replay });
  const atFork = replaySupply({ network: a.node.network, fetch: served(a.node), height: fork });
  const older = auditSupply({ network: a.node.network, fetch: served(a.node), published: { ...pubB, height: fork, tip: atFork.tip, ...atFork.fields }, replay: ahead.replay });
  assert.deepEqual([older.status, older.height, ahead.replay.height], ['verified', fork, fork + 1]);
});

test('a block the tool cannot have keeps the replay it holds: pending on that block at the height reached, with the same replay, and the next call goes on', async () => {
  const { node } = chainOf(12);
  const pub = await node.supplyAudit();
  const net = node.network;
  let out = auditSupply({ network: net, fetch: served(node), published: pub, budgetMs: 0 });
  while (out.replay.height < 9) out = auditSupply({ network: net, fetch: served(node), published: pub, budgetMs: 0, replay: out.replay });
  const kept = out.replay;
  // One failed read of block 9, where the tool asks whether the served chain still holds it: that
  // tells nothing of the chain, so the replay is kept, pending on that block.
  let fails = 1;
  const flaky = (h) => {
    if (h === 9 && fails > 0) {
      fails -= 1;
      throw new Error('EMFILE');
    }
    return served(node)(h);
  };
  out = auditSupply({ network: net, fetch: flaky, published: pub, budgetMs: 0, replay: kept });
  assert.deepEqual([out.status, out.reason, out.height, fails], ['pending', 'fetch_failed', 9, 0]);
  assert.equal(out.replay, kept, 'the same replay, handed back');
  assert.equal(kept.height, 9);
  // The next block not there, failing to read, or without its delivery ciphertexts: pending at 9,
  // with the same replay.
  const at10 = (serve) => (h) => (h === 10 ? serve(served(node)(h)) : served(node)(h));
  const gone = auditSupply({ network: net, fetch: at10(() => null), published: pub, replay: kept });
  const failed = auditSupply({ network: net, fetch: at10(() => { throw new Error('EIO'); }), published: pub, replay: kept });
  const lean = auditSupply({ network: net, fetch: at10((b) => ({ ...b, body: pruneDelivery(pruneProofs(b.body)) })), published: pub, replay: kept });
  for (const [r, reason] of [[gone, 'no_block'], [failed, 'fetch_failed'], [lean, 'lean_body']]) {
    assert.deepEqual([r.status, r.reason, r.height, r.replay === kept], ['pending', reason, 9, true], reason);
  }
  // The next call goes on from block 9: one read to see the chain holds it, then 10 to 12.
  const c = counted(node);
  try {
    const done = auditSupply({ network: net, fetch: served(node), published: pub, replay: out.replay });
    assert.deepEqual([done.status, done.height, 'replay' in done, c.reads], ['verified', 12, false, 4]);
    sameFigures(done, pub, 'the published figures');
  } finally {
    c.restore();
  }
});

test('a replay a broken rule ended, still held by the tool and handed back after the chain went over to an honest heavier branch, starts again: verified at the new tip, no stale mismatch', async () => {
  const { a, give, fork, onTime } = twoBranches(3, 3);
  const net = a.node.network;
  const pubA = await a.node.supplyAudit();
  let out = auditSupply({ network: net, fetch: served(a.node), published: pubA, budgetMs: 0 });
  while (out.replay.height < fork) out = auditSupply({ network: net, fetch: served(a.node), published: pubA, budgetMs: 0, replay: out.replay });
  const held = out.replay;
  // A server gives block fork + 1 with exactly one field broken: the replay breaks there. The
  // result hands back no replay, but the tool still holds the one it passed in.
  const attacked = (h) => (h === fork + 1 ? attackServed(a.node.block(h), 'template.bytes', (x) => x + 1n) : served(a.node)(h));
  const bad = auditSupply({ network: net, fetch: attacked, published: pubA, replay: held });
  assert.deepEqual([bad.status, bad.at, bad.height, 'replay' in bad, held.broken, held.height], ['mismatch', fork + 1, fork, false, true, fork]);
  // a goes over to b's honest branch, which forks above the block the replay reached.
  for (const m of onTime) assert.equal(give(a, m).ok, true);
  const pubB = await a.node.supplyAudit();
  assert.deepEqual([pubB.status, pubB.height], ['verified', fork + 3]);
  // Handed back, the broken replay is not gone on with (as the node's own audit never keeps one):
  // a new one starts, and the honest branch is verified.
  const again = auditSupply({ network: net, fetch: served(a.node), published: pubB, replay: held });
  assert.deepEqual([again.status, again.height, again.tip, again.check], ['verified', fork + 3, pubB.tip, undefined]);
  sameFigures(again, pubB, 'the branch figures');
});

test('a replay is bound to its whole network, name, book and genesis: one of the same genesis but another name or book is refused', async () => {
  const { node } = chainOf(3);
  const net = node.network;
  const pub = await node.supplyAudit();
  // The same genesis, as two networks given one genesis date would have. A tool of a network with
  // another book (figures published for it) is handed this network's replay; a tool of this
  // network is handed the replay of one with another name (a book names both, but a network
  // object carries each).
  const otherBook = { ...net, book: Buffer.alloc(48, 9) };
  const mine = supplyReplay(net);
  assert.throws(() => auditSupply({ network: otherBook, fetch: served(node), published: { ...pub, book: '09'.repeat(48) }, replay: mine }), /qr_supply/, 'book');
  const otherName = supplyReplay({ ...net, name: 'shear-other-q1' });
  assert.equal(otherName.genesis, pub.genesis);
  assert.throws(() => auditSupply({ network: net, fetch: served(node), published: pub, replay: otherName }), /qr_supply/, 'name');
  // The replay names the network it replays as the published figures do, and its own is taken.
  const own = supplyReplay(net);
  assert.deepEqual([own.network, own.book, own.genesis], [pub.network, pub.book, pub.genesis]);
  assert.equal(auditSupply({ network: net, fetch: served(node), published: pub, replay: own }).status, 'verified');
});

test('a stored block the node cannot read where it checks its kept replay leaves the audit pending, the replay kept: the next call goes on', async () => {
  const { node } = chainOf(12);
  const slow = await node.supplyAudit({ sliceMs: 0, budgetMs: 0 });
  assert.deepEqual([slow.status, slow.reason, slow.height, node.supplyReplayKept], ['pending', 'time_budget', 1, true]);
  const c = counted(node);
  const real = node.block;
  let fails = 1;
  node.block = (h) => {
    if (h === 1 && fails > 0) {
      fails -= 1;
      throw new Error('EIO');
    }
    return real(h);
  };
  try {
    const r = await node.supplyAudit({ sliceMs: 0, budgetMs: 0 });
    assert.deepEqual([r.status, r.reason, r.height, node.supplyReplayKept, fails], ['pending', 'fetch_failed', 1, true, 0]);
    assert.equal('refused' in r, false);
    // Read again, the block is there: the kept replay goes on from block 1 (one read to see the
    // chain holds it, then 2 to 12).
    c.reads = 0;
    const done = await node.supplyAudit({ sliceMs: 60_000 });
    assert.deepEqual([done.status, done.height, c.reads, node.supplyReplayKept], ['verified', 12, 12, false]);
  } finally {
    node.block = real;
    c.restore();
  }
});

test('a replay held at exactly the published height goes on: verified from it at once, with one read, not replayed again', async () => {
  const { node } = chainOf(12);
  const pub = await node.supplyAudit();
  let o = auditSupply({ network: node.network, fetch: served(node), published: pub, budgetMs: 0 });
  while (o.replay.height < 3) o = auditSupply({ network: node.network, fetch: served(node), published: pub, budgetMs: 0, replay: o.replay });
  // Figures of the same chain at height 3 (another node on it, or this one's earlier figures).
  const at3 = replaySupply({ network: node.network, fetch: served(node), height: 3 });
  const pub3 = { ...pub, height: 3, tip: at3.tip, ...at3.fields };
  const c = counted(node);
  try {
    const r = auditSupply({ network: node.network, fetch: served(node), published: pub3, replay: o.replay });
    assert.deepEqual([r.status, r.height, r.tip, c.reads], ['verified', 3, at3.tip, 1], 'one read to see the chain holds block 3, no block replayed');
    sameFigures(r, pub3, 'the figures at 3');
  } finally {
    c.restore();
  }
});

test('a block at the held height that cannot be decoded starts the replay again, and is a mismatch there, never pending', async () => {
  const { node } = chainOf(12);
  const pub = await node.supplyAudit();
  let o = auditSupply({ network: node.network, fetch: served(node), published: pub, budgetMs: 0 });
  while (o.replay.height < 9) o = auditSupply({ network: node.network, fetch: served(node), published: pub, budgetMs: 0, replay: o.replay });
  const kept = o.replay;
  // The server now gives block 9 with a header that is no header (ten zero bytes): a broken block,
  // not a failed read.
  const broken = (h) => (h === 9 ? { ...node.block(9), header: Buffer.alloc(10) } : served(node)(h));
  const r = auditSupply({ network: node.network, fetch: broken, published: pub, replay: kept });
  assert.deepEqual([r.status, r.at, r.height, 'replay' in r], ['mismatch', 9, 8, false]);
  assert.match(r.check, /^block:/);
  assert.equal(kept.height, 9, 'the replay passed in was not gone on with');
});

test('a stored block the node cannot read where it checks its replay between slices leaves the audit pending there, the replay kept; after a reorg in that yield, no false mismatch', async () => {
  // Height 3: its first read is the step of block 3, its second the check after the yield that
  // follows (a fresh audit reads no block before its first step, so only the check between
  // slices reads a block a second time).
  const { node } = chainOf(12);
  const real = node.block.bind(node);
  let reads3 = 0;
  node.block = (h) => {
    if (h === 3 && ++reads3 === 2) throw new Error('EIO');
    return real(h);
  };
  try {
    const r = await node.supplyAudit({ sliceMs: 0 });
    assert.deepEqual([r.status, r.reason, r.height, node.supplyReplayKept, reads3], ['pending', 'fetch_failed', 3, true, 2]);
  } finally {
    delete node.block;
  }
  // The real harm: the chain goes over to another branch during the yield, and the read of the
  // kept replay's block fails. The audit is pending there; the next call sees the branch and
  // starts again: verified at its tip, never a mismatch kept for it.
  const { a, give, fork, onTime, idOf } = twoBranches(3, 3);
  const realA = a.node.block.bind(a.node);
  let readsFork = 0;
  a.node.block = (h) => {
    if (h === fork + 1 && ++readsFork === 2) {
      for (const m of onTime) assert.equal(give(a, m).ok, true);
      throw new Error('EIO');
    }
    return realA(h);
  };
  try {
    const r = await a.node.supplyAudit({ sliceMs: 0 });
    assert.deepEqual([r.status, r.reason, r.height, a.node.supplyReplayKept], ['pending', 'fetch_failed', fork + 1, true]);
    assert.equal(tipOf(a), idOf(onTime[2]));
  } finally {
    delete a.node.block;
  }
  const next = await a.node.supplyAudit({ sliceMs: 60_000 });
  assert.deepEqual([next.status, next.height, next.tip], ['verified', fork + 3, idOf(onTime[2])]);
});
