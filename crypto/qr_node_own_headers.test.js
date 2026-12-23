// checkHeaders and hashesAhead (crypto/qr/node.js) at a node that has the blocks, at one that
// has none, and at one that has another branch: the same run and the same refusals.
import test from 'node:test';
import assert from 'node:assert/strict';
import { decodeHeader } from './qr/block.js';
import { HASH_AHEAD_LATER } from './qr/ledger.js';
import { MemoryStore } from './qr/store.js';
import { blockWork, meetsWork, HEADER_AHEAD_MS } from './qr/share_dag.js';
import { walletKeys, devNode, devShareHash, honestNodeMiner, attackHeader } from './qr/dev_kit.js';

const N = 6;
const FORK = 3;
const hexes = (list) => list.map((b) => b.toString('hex'));

// A hash that counts what it makes, and records what it is given to make off the thread.
function countingHash() {
  const log = { made: 0, later: [] };
  const shareHash = (header) => {
    log.made += 1;
    return devShareHash(header);
  };
  Object.defineProperty(shareHash, HASH_AHEAD_LATER, { value: (list) => {
    log.later.push(hexes(list));
    return Object.assign(Promise.resolve(list.length), { stop: () => {} });
  } });
  return { shareHash, log };
}

// A chain of N honest blocks, and a branch of it with more work: the same blocks up to FORK,
// then others, mined by a second node.
let made = null;
function chains() {
  if (made) return made;
  const mine = (x, count) => {
    const miner = honestNodeMiner({ node: x.node, keys: walletKeys(), clock: x.clock });
    return Array.from({ length: count }, () => miner.mine().block);
  };
  const a = devNode();
  const own = mine(a, N);
  const b = devNode();
  b.clock.ms = a.clock.ms;
  for (const block of own.slice(0, FORK)) assert.equal(b.node.acceptBlock(block).ok, true);
  const branch = [...own.slice(0, FORK), ...mine(b, N + 1 - FORK)];
  const nowMs = a.clock.ms > b.clock.ms ? a.clock.ms : b.clock.ms;
  made = { own, branch, ownHeaders: own.map((x) => x.header), branchHeaders: branch.map((x) => x.header), nowMs };
  assert.ok(!made.ownHeaders[FORK].equals(made.branchHeaders[FORK]));
  return made;
}

// A node opened again on a store that holds these blocks, taken one after another.
// ahead: it does its work ahead.
function reopened(blocks, { ahead = false } = {}) {
  const { nowMs } = chains();
  const store = new MemoryStore({ snapshotEvery: 1, keepRecent: 1000 });
  const first = devNode({ store, clock: { ms: nowMs } });
  for (const block of blocks) assert.equal(first.node.acceptBlock(block).ok, true);
  const { shareHash, log } = countingHash();
  const x = devNode({ store, clock: { ms: nowMs }, shareHash, ...(ahead ? { proofsAhead: async () => 0 } : {}) });
  assert.deepEqual([x.node.height, x.node.replayed], [first.node.height, 0]);
  assert.ok(x.node.tip.id.equals(first.node.tip.id));
  return { ...x, log };
}
// A node with none of these blocks.
function stranger() {
  const { shareHash, log } = countingHash();
  return { ...devNode({ clock: { ms: chains().nowMs }, shareHash }), log };
}
function cost(x, fn) {
  const before = x.log.made;
  const r = fn();
  return [r, x.log.made - before];
}
const refusal = ({ ok, reason, height }) => ({ ok, reason, height });
// What a run says: its headers, its blocks, and the work up to each.
const runOf = (run) => ({ headers: hexes(run.headers), ids: hexes(run.chain.map((c) => c.id)), cum: [...run.cum], work: run.work, tip: run.tip });

test('checkHeaders gives the node\'s own chain the run a node without the blocks gives it', () => {
  const { own, ownHeaders } = chains();
  const x = reopened(own);
  const [checked, hashes] = cost(x, () => x.node.checkHeaders(ownHeaders, 0));
  assert.deepEqual([checked.ok, checked.run?.length, hashes], [true, N, 0]);
  // The run is the one a node without the blocks has.
  const z = stranger();
  const [full, all] = cost(z, () => z.node.checkHeaders(ownHeaders, 0));
  assert.deepEqual([full.ok, all], [true, N]);
  assert.deepEqual(runOf(checked.run), runOf(full.run));
});

test('checkHeaders goes on with a run, and starts one at any height of the node\'s chain', () => {
  const { own, ownHeaders } = chains();
  const x = reopened(own);
  const [first, one] = cost(x, () => x.node.checkHeaders(ownHeaders.slice(0, 2), 0));
  assert.deepEqual([first.ok, first.run?.length, one], [true, 2, 0]);
  const [rest, two] = cost(x, () => x.node.checkHeaders(ownHeaders.slice(2), first.run));
  assert.deepEqual([rest.ok, rest.run === first.run, first.run.length, two], [true, true, N, 0]);
  for (let k = 1; k < N; k++) {
    const y = reopened(own);
    const [checked, hashes] = cost(y, () => y.node.checkHeaders(ownHeaders.slice(k), k));
    assert.deepEqual([checked.ok, checked.run?.length, hashes], [true, N - k, 0], `from height ${k}`);
    assert.ok(checked.run.tip.id.equals(y.node.tip.id));
  }
});

test('checkHeaders gives a branch the run a node without the blocks gives it', () => {
  const { own, branchHeaders } = chains();
  const x = reopened(own);
  const [checked, hashes] = cost(x, () => x.node.checkHeaders(branchHeaders, 0));
  assert.deepEqual([checked.ok, hashes], [true, branchHeaders.length - FORK]);
  const z = stranger();
  const [full, all] = cost(z, () => z.node.checkHeaders(branchHeaders, 0));
  assert.deepEqual([full.ok, all], [true, branchHeaders.length]);
  assert.deepEqual(runOf(checked.run), runOf(full.run));
});

test('checkHeaders judges the work of a header that is not the node\'s own block at its height', () => {
  const { own, ownHeaders, branchHeaders } = chains();
  // Another valid block at a height the node has.
  const x = reopened(own);
  const [other, one] = cost(x, () => x.node.checkHeaders([branchHeaders[FORK]], FORK));
  assert.deepEqual([other.ok, other.run?.length, one], [true, 1, 1]);
  // A header that differs from the node's own block and does not show the work.
  const { bits } = decodeHeader(ownHeaders[FORK]);
  let weak = ownHeaders[FORK];
  for (let n = 1n; meetsWork(devShareHash(weak), blockWork(bits)); n += 1n) weak = attackHeader(ownHeaders[FORK], 'nonce', () => n);
  const refused = { ok: false, reason: 'block_work', height: FORK + 1 };
  const y = reopened(own);
  const [alone, two] = cost(y, () => y.node.checkHeaders([weak], FORK));
  assert.deepEqual([refusal(alone), two], [refused, 1]);
  const z = reopened(own);
  const [after, three] = cost(z, () => z.node.checkHeaders([...ownHeaders.slice(0, FORK), weak], 0));
  assert.deepEqual([refusal(after), three], [refused, 1]);
});

test('checkHeaders refuses a header that does not join, and one ahead of the clock', () => {
  const { own, ownHeaders } = chains();
  const x = reopened(own);
  const [gap, one] = cost(x, () => x.node.checkHeaders([ownHeaders[0], ownHeaders[2]], 0));
  assert.deepEqual([refusal(gap), one], [{ ok: false, reason: 'header_prev', height: 2 }, 0]);
  const y = reopened(own);
  y.clock.ms = decodeHeader(ownHeaders[FORK]).timeMs - HEADER_AHEAD_MS - 1n;
  const [early, two] = cost(y, () => y.node.checkHeaders(ownHeaders, 0));
  assert.deepEqual([refusal(early), two], [{ ok: false, reason: 'block_time_ahead', height: FORK + 1 }, 0]);
});

test('checkHeaders after a reorganisation: the chain the node went over to, and the one it left', () => {
  const { own, branch, ownHeaders, branchHeaders } = chains();
  const x = reopened([...own, ...branch.slice(FORK)]);
  assert.ok(x.node.at(branch.length).id.equals(x.node.tip.id) && x.node.height === branch.length);
  const [now, none] = cost(x, () => x.node.checkHeaders(branchHeaders, 0));
  assert.deepEqual([now.ok, now.run?.length, none], [true, branch.length, 0]);
  const [left, hashes] = cost(x, () => x.node.checkHeaders(ownHeaders, 0));
  assert.deepEqual([left.ok, left.run?.length, hashes], [true, N, N - FORK]);
});

test('hashesAhead at a node that has the blocks, and for a branch', async () => {
  const { own, ownHeaders, branchHeaders } = chains();
  const x = reopened(own, { ahead: true });
  assert.equal(x.node.checksAhead, true);
  const later = async (list, onto) => {
    x.log.later.length = 0;
    await x.node.hashesAhead(list, onto).ready;
    return [...x.log.later];
  };
  assert.deepEqual(await later(ownHeaders, 0), []);
  assert.deepEqual(await later(ownHeaders.slice(FORK), FORK), []);
  assert.deepEqual(await later(branchHeaders, 0), [hexes(branchHeaders.slice(FORK))]);
  // The same onto a run that goes on.
  const { run } = x.node.checkHeaders(ownHeaders.slice(0, 2), 0);
  assert.deepEqual(await later(ownHeaders.slice(2), run), []);
  assert.deepEqual(await later(branchHeaders.slice(2), run), [hexes(branchHeaders.slice(FORK))]);
});
