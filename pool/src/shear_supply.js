// The pool's public supply figures (Technical Paper section 6, the Public Supply Audit; Owner
// GO C-1185): the pool's node's chain is replayed from genesis with the audit's replay
// (crypto/qr/supply.js) and this keeps the replay going, block by block, as the chain grows.
// What it gives out is the replay's own figures with the height they were checked to, as
// plain fields: nothing here is typed in, and a figure is never given for a height the replay
// has not reached.
//
// The replay is a second ledger, share DAG and payout: every share hash and every proof still
// held is checked again, apart from the node. On a public chain that is seconds of work for
// one block (a share's hash alone is a fifth of a second), and a block cannot be cut into
// smaller pieces. So a pool runs the replay on a thread of its own (shear_supply_worker.js):
// this thread, which serves miners, only hands that one the next block's bytes and keeps the
// last result, and is never held by the replay. It starts once the pool has caught up with
// its Sentinel node. (Without `spec` the replay runs where it is called, a block at a time:
// for tests and tools, which have no miners to keep waiting.)
//
// The status is the audit's (supply.js): 'verified' when every block to `height` passed with
// its proofs checked again; 'unproven' when every block passed but some came without their
// proofs (dropped 1,000 blocks down), which are then not checked; 'mismatch' when a block
// broke a rule (`at` names it; the figures are of the chain before it) or the node's own
// ledger holds another figure than the replay at the same tip; 'pending' while the pool is
// not caught up with its node, or the replay is more than one block short of the node's tip,
// or one block short of a tip that is not on the branch it replayed (a reorg it has not
// followed yet), or could not have or judge the next block (`reason`, a fixed code).
// `difference` is what is given out less what the replay holds: "0" with 'verified' and
// 'unproven', and null where there is no checked figure to compare. Figures are in rho, as
// decimal text: a JSON number cannot hold every one.
import { Worker } from 'node:worker_threads';
import { supplyReplay, supplyHeader, SUPPLY_FIELDS } from '../../crypto/qr/supply.js';
import { headerId } from '../../crypto/qr/block.js';

export const SUPPLY_IDLE_MS = 1_000;
// The most the replay's thread may hold on its heap, in MB: a replay that ran away ends
// alone (and is started again), and never takes the memory of the thread that serves miners.
export const SUPPLY_HEAP_MB = 1024;
// The least time between two starts of the replay's thread.
export const SUPPLY_REOPEN_MS = 30_000;
// A replay this many blocks short of the tip still speaks for the chain: a new block is
// replayed within moments, and the height it was checked to is always given.
export const SUPPLY_LAG_BLOCKS = 1;

const hex = (b) => b.toString('hex');

// The replay where it is called.
function inlineStepper(network) {
  let replay = supplyReplay(network);
  return {
    threaded: false,
    thread: null,
    async reset() {
      replay = supplyReplay(network);
      return { result: replay.result(), stuck: null, tookMs: 0 };
    },
    async step(block) {
      const from = Date.now();
      const want = replay.height + 1;
      let r;
      try {
        r = replay.step((h) => {
          if (h !== want) throw new Error('supply_block');
          return block;
        });
      } catch {
        r = replay.pending('fetch_failed');
      }
      const tookMs = Date.now() - from;
      if (r === null) return { result: replay.result(), stuck: null, tookMs };
      if (r.status === 'mismatch') return { result: r, stuck: null, tookMs };
      return { result: replay.result(), stuck: r.reason, tookMs };
    },
    close() {},
  };
}

// The replay on its own thread. One message is on its way at a time. A thread that ended, or
// could not build its network, answers every call with null; a reset then starts another,
// which has no block yet, but not sooner than `reopenMs` after the last was started (a
// thread that cannot start is not started time after time).
function threadStepper(spec, reopenMs) {
  let worker = null;
  let openedAt = 0;
  let waiting = null;
  let up = null;
  const answer = (m) => {
    const w = waiting;
    waiting = null;
    if (w !== null) w(m);
  };
  const open = () => {
    openedAt = Date.now();
    worker = new Worker(new URL('./shear_supply_worker.js', import.meta.url), { workerData: spec, resourceLimits: { maxOldGenerationSizeMb: SUPPLY_HEAP_MB } });
    worker.unref();
    const mine = worker;
    up = new Promise((resolve) => {
      waiting = resolve;
    });
    // (A thread that was replaced, or closed, has nobody waiting on it.)
    const gone = () => {
      if (worker !== mine) return;
      worker = null;
      answer(null);
    };
    mine.on('message', (m) => {
      if (m !== null && typeof m === 'object' && m.t === 'state') {
        if (worker === mine) answer(m);
        return;
      }
      // It could not build its network: it is ended here, so that the next start is a new thread.
      mine.terminate();
      gone();
    });
    mine.on('error', gone);
    mine.on('exit', gone);
  };
  const call = (msg) => new Promise((resolve) => {
    if (worker === null) {
      resolve(null);
      return;
    }
    waiting = resolve;
    try {
      worker.postMessage(msg);
    } catch {
      // What cannot be sent is not waited for.
      waiting = null;
      resolve(null);
    }
  });
  open();
  return {
    threaded: true,
    get thread() {
      return worker;
    },
    async reset() {
      if (worker === null) {
        if (Date.now() - openedAt < reopenMs) return null;
        open();
      }
      // The first answer of a new thread says it is ready.
      if (up !== null) {
        const first = await up;
        up = null;
        if (first === null) return null;
      }
      return call({ t: 'reset' });
    },
    async step(block) {
      if (up !== null) {
        const first = await up;
        up = null;
        if (first === null) return null;
      }
      return call({ t: 'step', block });
    },
    close() {
      const w = worker;
      worker = null;
      answer(null);
      return w === null ? undefined : w.terminate();
    },
  };
}

// node: the pool's node (QNode, with a network name). ready(): whether the pool has caught up
// with the node it follows. spec: how the replay's own thread builds the network
// ({ kind: 'regtest', genesisTimeMs }: the developer node; { kind: 'regtest-chain', regtestGenesis,
// verifyDir }: a developer chain behind its Sentinel node; or { kind: 'testnet', genesis,
// genesisPay, verifyDir });
// null runs the replay where tick() is called. start: false for a test that steps it by hand.
// sliceMs: for how long one tick goes on taking blocks (it always takes one).
// reopenMs: the least time between two starts of the replay's thread.
// Returns { read(), tick(), close(), timing, threaded, thread }.
export function openShearSupply({ node, ready = () => true, spec = null, sliceMs = 0, idleMs = SUPPLY_IDLE_MS, start = true, reopenMs = SUPPLY_REOPEN_MS } = {}) {
  if (!node || typeof node.block !== 'function' || typeof ready !== 'function') throw new Error('supply_service');
  const head = supplyHeader(node.network);
  const stepper = spec === null ? inlineStepper(node.network) : threadStepper(spec, reopenMs);
  // The last result of the replay, the reason it could not go on (or null), and the block a
  // broken rule ended it on ({ at, id }, or null).
  let last = supplyReplay(node.network).result();
  let stuck = null;
  let broken = null;
  // The replay's thread gave no answer: it has ended, and what it held with it. The replay
  // starts again from genesis on another.
  let lost = false;
  let closed = false;
  let busy = false;
  let timer = null;
  // For whoever runs the pool: the slices that ran and the blocks they took; the longest
  // replay of one block, on whichever thread it ran; and the longest this thread itself was
  // kept by one block (reading it and handing it over).
  const timing = { ticks: 0, blocks: 0, maxTickMs: 0, maxHereMs: 0 };

  const idAt = (h) => {
    try {
      return h <= node.height ? hex(headerId(node.block(h).header)) : null;
    } catch {
      return null;
    }
  };
  const took = (answer) => {
    if (answer === null) {
      stuck = 'fetch_failed';
      lost = true;
      return false;
    }
    last = answer.result;
    stuck = answer.stuck;
    if (answer.tookMs > timing.maxTickMs) timing.maxTickMs = answer.tookMs;
    return true;
  };

  // One slice of the replay: the blocks it took.
  async function tick() {
    if (closed || busy || !ready()) return 0;
    busy = true;
    let blocks = 0;
    try {
      timing.ticks += 1;
      const from = Date.now();
      for (;;) {
        const top = node.height;
        if (broken !== null) {
          // A replay a broken rule ended says so for as long as the chain holds that block.
          if (idAt(broken.at) === broken.id) break;
          broken = null;
          if (!took(await stepper.reset())) break;
        }
        if (lost) {
          const again = await stepper.reset();
          if (again === null) {
            stuck = 'fetch_failed';
            break;
          }
          lost = false;
          took(again);
        }
        // The replay goes on only while the chain still holds the block it reached.
        if (last.height > top) {
          if (!took(await stepper.reset())) break;
        } else if (last.height > 0) {
          const id = idAt(last.height);
          if (id === null) {
            stuck = 'fetch_failed';
            break;
          }
          if (id !== last.tip && !took(await stepper.reset())) break;
        }
        stuck = null;
        if (last.height >= top) break;
        const here = Date.now();
        let block;
        try {
          block = node.block(last.height + 1);
        } catch {
          stuck = 'fetch_failed';
          break;
        }
        const going = stepper.step(block);
        const kept = Date.now() - here;
        if (kept > timing.maxHereMs) timing.maxHereMs = kept;
        const before = last.height;
        if (!took(await going) || closed) break;
        if (last.status === 'mismatch') {
          broken = { at: last.at, id: idAt(last.at) };
          break;
        }
        if (last.height > before) blocks += 1;
        if (stuck !== null || Date.now() - from >= sliceMs) break;
      }
    } finally {
      timing.blocks += blocks;
      busy = false;
    }
    return blocks;
  }

  function loop() {
    if (closed) return;
    tick().catch(() => {
      stuck = 'fetch_failed';
    }).then(() => {
      if (closed) return;
      const more = broken === null && stuck === null && last.height < node.height && ready();
      timer = setTimeout(loop, more ? 0 : idleMs);
      timer.unref?.();
    });
  }
  if (start) {
    timer = setTimeout(loop, 0);
    timer.unref?.();
  }

  return {
    tick,
    threaded: stepper.threaded,
    // The replay's thread, or null where it has none (for one who must end it, and tests).
    get thread() {
      return stepper.thread;
    },
    get timing() {
      return { ...timing };
    },
    // The figures as they are given out: read from what the replay last made, with no work.
    read() {
      const tipHeight = node.height;
      const out = { ok: true, ...head, status: 'pending', height: last.height, tip: last.tip, tipHeight };
      for (const k of SUPPLY_FIELDS) out[k] = last.fields[k].toString();
      out.difference = null;
      out.proofsChecked = last.proofsChecked.map((run) => [...run]);
      out.proofsUnchecked = last.proofsUnchecked.map((run) => [...run]);
      if (broken !== null) return { ...out, status: 'mismatch', at: broken.at };
      if (stuck !== null) return { ...out, reason: stuck };
      // A pool short of the node it follows holds an old chain: its figures are of no use as today's.
      if (!ready()) return { ...out, reason: 'time_budget' };
      const short = tipHeight - last.height;
      if (short > SUPPLY_LAG_BLOCKS || short < 0) return { ...out, reason: 'time_budget' };
      // One block short: the figures speak for the chain only while the block they were
      // checked to is still on it. After a reorg they are of the branch that was left.
      if (short === 1 && last.height > 0 && idAt(last.height) !== last.tip) return { ...out, reason: 'time_budget' };
      if (short === 0) {
        // At the node's own tip the two ledgers hold the same chain: the node's must agree.
        if (last.tip !== hex(node.tip.id)) return { ...out, reason: 'time_budget' };
        if (last.fields.lockedShe !== node.ledger.lockedRho() || last.fields.lockedReturnMinted !== node.ledger.reserveMinted) return { ...out, status: 'mismatch', at: last.height };
      }
      return { ...out, status: last.status, difference: '0' };
    },
    close() {
      closed = true;
      if (timer !== null) clearTimeout(timer);
      return stepper.close();
    },
  };
}
