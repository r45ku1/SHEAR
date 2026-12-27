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
// broke a rule (`at` names it; the figures are of the chain before it) or, at the node's own
// tip, the node's ledger held another lockedShe or lockedReturnMinted than the replay (only
// these two are held to the node's; the other figures are the replay's own; `at` names that
// tip), each said for as long as the chain holds that block; 'pending' while
// the pool is not caught up with its node, or the replay is more than one block short of the
// node's tip, or one block short of a tip that is not on the branch it replayed (a reorg it
// has not followed yet), or could not have or judge the next block, or the chain could not
// be read to tell (`reason`, a fixed code).
// `difference` is what is given out less what the replay holds: "0" with 'verified' and
// 'unproven', and null where there is no checked figure to compare. Figures are in rho, as
// decimal text: a JSON number cannot hold every one.
import { Worker } from 'node:worker_threads';
import { supplyReplay, supplyHeader, SUPPLY_FIELDS } from '../../crypto/qr/supply.js';
import { supplyRing } from './shear_supply_ring.js';

export const SUPPLY_IDLE_MS = 1_000;
// The most the replay's thread may hold on its heap, in MB: a replay that ran away ends
// alone (and is started again), and never takes the memory of the thread that serves miners.
export const SUPPLY_HEAP_MB = 1024;
// The least time between two starts of the replay's thread.
export const SUPPLY_REOPEN_MS = 30_000;
// A replay this many blocks short of the tip still speaks for the chain: a new block is
// replayed within moments, and the height it was checked to is always given.
export const SUPPLY_LAG_BLOCKS = 1;
// Why figures that were checked are not today's, named for what is behind: the pool is behind
// the node it follows (pool_behind), the replay is behind the pool's chain (replay_behind), the
// block they were checked to is on a branch the chain has left (branch_left), or the chain
// could not be read to tell (chain_unread).
export const SUPPLY_BEHIND_REASONS = Object.freeze(['pool_behind', 'replay_behind', 'branch_left', 'chain_unread']);
// Every reason a 'pending' answer gives: those above, and why the replay could not go on: the
// block could not be had (fetch_failed, no_block), came without the body it needs (lean_body),
// or could not be judged (no_verdict).
export const SUPPLY_REASONS = Object.freeze([...SUPPLY_BEHIND_REASONS, 'fetch_failed', 'no_block', 'lean_body', 'no_verdict']);
// At how many heights the replay's newest result is held (the highest it reached), so that
// after a reorg the figures of the highest of those blocks the chain still holds are given
// while the replay goes again from genesis.
export const SUPPLY_HELD = 16;
// The pool works the public answer out itself, whenever the chain or the replay has moved
// since the last one (looked at every SUPPLY_ANSWER_EVERY_MS, apart from the replay's slices,
// which may wait seconds on its thread for one block), on a budget of its own on the miners'
// thread: SUPPLY_ANSWER_MS_PER_SEC of each second, with a burst of SUPPLY_ANSWER_BURST_MS (an
// answer reads a few dozen heads at most). A viewer reads the answer worked out (read()), so
// no viewer can keep it from being worked out, nor spend this budget.
export const SUPPLY_ANSWER_EVERY_MS = 250;
export const SUPPLY_ANSWER_MS_PER_SEC = 20;
export const SUPPLY_ANSWER_BURST_MS = 100;

const hex = (b) => b.toString('hex');
// A head the chain could not read (headAt), told apart from a height above the tip.
const UNREAD = Symbol('unread');

// The replay where it is called.
function inlineStepper(network) {
  const ring = supplyRing();
  let replay = supplyReplay(network);
  return {
    threaded: false,
    thread: null,
    // From the save at that height with that tip, or (null) from genesis.
    async reset(height = null, tip = null) {
      replay = ring.start(network, height, tip);
      return { result: replay.result(), stuck: null, tookMs: 0, saves: ring.list() };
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
      if (r === null) {
        ring.after(replay);
        return { result: replay.result(), stuck: null, tookMs, saves: ring.list() };
      }
      if (r.status === 'mismatch') return { result: r, stuck: null, tookMs, saves: ring.list() };
      return { result: replay.result(), stuck: r.reason, tookMs, saves: ring.list() };
    },
    close() {},
  };
}

// The replay on its own thread. One message is on its way at a time. A thread that ended, or
// could not build its network, answers every call with null; a reset then starts another,
// which has no block yet, but not sooner than `reopenMs` after the last was started (a
// thread that cannot start is not started time after time).
// onFault(): a thread that could not start (said once until one starts).
function threadStepper(spec, reopenMs, onFault = () => {}) {
  let worker = null;
  let started = false;
  let said = false;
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
    let up1 = false;
    const gone = () => {
      if (worker !== mine) return;
      worker = null;
      if (!up1 && !said) {
        said = true;
        try {
          onFault();
        } catch {
          // (What cannot be said stops nothing.)
        }
      }
      answer(null);
    };
    mine.on('message', (m) => {
      if (m !== null && typeof m === 'object' && m.t === 'state') {
        if (!up1) {
          up1 = true;
          started = true;
          said = false;
        }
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
    get started() {
      return started;
    },
    get thread() {
      return worker;
    },
    async reset(height = null, tip = null) {
      // (A new thread holds no save: it starts from genesis.)
      if (worker === null) {
        if (Date.now() - openedAt < reopenMs) return null;
        open();
        height = null;
        tip = null;
      }
      // The first answer of a new thread says it is ready.
      if (up !== null) {
        const first = await up;
        up = null;
        if (first === null) return null;
      }
      return call({ t: 'reset', height, tip });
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
// ({ kind: 'regtest', genesisTimeMs }, { kind: 'regtest-chain', regtestGenesis, verifyDir } or
// { kind: 'mainnet', verifyDir });
// null runs the replay where tick() is called. start: false for a test that steps it by hand.
// sliceMs: for how long one tick goes on taking blocks (it always takes one).
// reopenMs: the least time between two starts of the replay's thread.
// onFault(): the replay's thread could not start (the pool says `supply_unstarted`). The
// answer is then what it is with no replay: `verified` at #0 while the tip is genesis,
// `pending` with `pool_behind` while the pool is behind its node, and `pending` with
// `fetch_failed` once there is a block to replay; the thread is started again at most once
// in `reopenMs`.
// answerEveryMs: how often the pool looks whether the answer is to be worked out again.
// Returns { read(), refresh(), tick(), close(), timing, threaded, thread }.
export function openShearSupply({ node, ready = () => true, spec = null, sliceMs = 0, idleMs = SUPPLY_IDLE_MS, start = true, reopenMs = SUPPLY_REOPEN_MS, onFault = () => {}, answerEveryMs = SUPPLY_ANSWER_EVERY_MS } = {}) {
  if (!node || typeof node.block !== 'function' || typeof ready !== 'function' || typeof onFault !== 'function') throw new Error('supply_service');
  const head = supplyHeader(node.network);
  const stepper = spec === null ? inlineStepper(node.network) : threadStepper(spec, reopenMs, onFault);
  // The last result of the replay, the reason it could not go on (or null), and the block a
  // broken rule ended it on ({ at, id }, or null).
  let last = supplyReplay(node.network).result();
  // The replay's newest result at each of the SUPPLY_HELD highest heights it reached, lowest
  // first (hold()).
  const held = [];
  let stuck = null;
  let broken = null;
  // The block at whose height, as the node's tip, the node's ledger held other figures than
  // the replay ({ at, id }, or null). It is kept as a broken block is, for as long as the
  // chain holds that block: the replay's figures are never called verified past it.
  let drift = null;
  // The replay's thread gave no answer: it has ended, and what it held with it. The replay
  // starts again from genesis on another.
  let lost = false;
  let closed = false;
  let busy = false;
  let timer = null;
  let answerTimer = null;
  // The last answer worked out and what it was worked out from (refresh(), read()).
  let memo = null;
  // The pool's own budget for working the answer out (SUPPLY_ANSWER_MS_PER_SEC). A slow read
  // is owed for, but never more than one burst.
  const own = { ms: SUPPLY_ANSWER_BURST_MS, at: performance.now() };
  const ownSpend = (work) => {
    const from = performance.now();
    own.ms = Math.min(SUPPLY_ANSWER_BURST_MS, own.ms + ((from - own.at) * SUPPLY_ANSWER_MS_PER_SEC) / 1000);
    own.at = from;
    if (own.ms <= 0) return undefined;
    try {
      return work();
    } finally {
      const now = performance.now();
      own.ms = Math.max(-SUPPLY_ANSWER_BURST_MS, own.ms - (now - from));
      own.at = now;
    }
  };
  // For whoever runs the pool: the slices that ran and the blocks they took; the longest
  // replay of one block, on whichever thread it ran; and the longest this thread itself was
  // kept by one block (reading it and handing it over).
  const timing = { ticks: 0, blocks: 0, maxTickMs: 0, maxHereMs: 0 };

  // The id of the block at a height: null above the tip, UNREAD where the chain could not be
  // read (a store fault). Only the first is the chain leaving a block. `unreads` counts the
  // reads that failed, so that an answer worked out from one is not kept.
  let unreads = 0;
  // How a head is read: as it is, or, for a viewer's answer not worked out yet, each read
  // within that request's share of the explorer's budget (read()). A share that is spent
  // throws, and that ends the answer: it is never given from part of its reads.
  const plain = (read) => read();
  let reader = plain;
  const headAt = (h) => {
    if (h > node.height) return null;
    let fault = false;
    const head = reader(() => {
      try {
        // (The head alone: a block's body is never read to answer.)
        return node.at(h);
      } catch {
        fault = true;
        return null;
      }
    });
    try {
      if (!fault) return hex(Buffer.from(head.id));
    } catch {
      // (A head with no id is a head that could not be read.)
    }
    unreads += 1;
    return UNREAD;
  };
  const idAt = (h) => {
    const id = headAt(h);
    return id === UNREAD ? null : id;
  };
  // The node's ledger agrees with a result of the replay at the node's own tip, on the two
  // figures held to it.
  const ledgerAgrees = (r) => r.fields.lockedShe === node.ledger.lockedRho() && r.fields.lockedReturnMinted === node.ledger.reserveMinted;
  // A result of the replay is held at its height, in place of any held there before: after a
  // reorg the replay reaches heights again on the branch the chain took, and its newest
  // result at a height is the one that may still be on the chain. Results above it (of a
  // branch that may have been left) stay until the replay reaches them, or fall out as the
  // lowest of more than SUPPLY_HELD heights.
  const hold = (r) => {
    let i = held.length;
    while (i > 0 && held[i - 1].height > r.height) i -= 1;
    if (i > 0 && held[i - 1].height === r.height) held[i - 1] = r;
    else held.splice(i, 0, r);
    if (held.length > SUPPLY_HELD) held.shift();
  };
  // The saves the replay keeps (shear_supply_ring.js): heights and tips, as it last said.
  let saves = [];
  // A step of the replay is on its way (its thread hashes then).
  let stepping = false;
  // Where the replay goes again from: the newest save whose block the chain still holds, or
  // genesis.
  const rewind = () => {
    for (let i = saves.length - 1; i >= 0; i--) {
      const s = saves[i];
      if (s.height <= node.height && idAt(s.height) === s.tip) return stepper.reset(s.height, s.tip);
    }
    return stepper.reset();
  };
  const took = (answer) => {
    if (answer === null) {
      stuck = 'fetch_failed';
      lost = true;
      saves = [];
      return false;
    }
    saves = Array.isArray(answer.saves) ? answer.saves : [];
    last = answer.result;
    stuck = answer.stuck;
    if (last.height > 0 && last.status !== 'mismatch') hold(last);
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
      // A ledger mismatch goes once the chain leaves its block (a head that could not be read
      // is not the chain leaving it).
      if (drift !== null) {
        const id = headAt(drift.at);
        if (id !== drift.id && id !== UNREAD) drift = null;
      }
      for (;;) {
        const top = node.height;
        if (broken !== null) {
          // A replay a broken rule ended says so for as long as the chain holds that block. A
          // head that could not be read is not the chain leaving it: the mismatch is kept.
          const id = headAt(broken.at);
          if (id === broken.id || id === UNREAD) break;
          broken = null;
          if (!took(await rewind())) break;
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
          if (!took(await rewind())) break;
        } else if (last.height > 0) {
          const id = idAt(last.height);
          if (id === null) {
            stuck = 'chain_unread';
            break;
          }
          if (id !== last.tip && !took(await rewind())) break;
        }
        stuck = null;
        if (last.height >= top) break;
        const here = Date.now();
        let block;
        // The id of the block handed over, read with it: the one a broken rule is of, whatever
        // the chain holds by the time the replay answers.
        let handed;
        try {
          handed = idAt(last.height + 1);
          block = node.block(last.height + 1);
        } catch {
          stuck = 'fetch_failed';
          break;
        }
        if (handed === null) {
          stuck = 'chain_unread';
          break;
        }
        stepping = true;
        const going = stepper.step(block).finally(() => {
          stepping = false;
        });
        const kept = Date.now() - here;
        if (kept > timing.maxHereMs) timing.maxHereMs = kept;
        const before = last.height;
        if (!took(await going) || closed) break;
        if (last.status === 'mismatch') {
          broken = { at: last.at, id: last.at === before + 1 ? handed : idAt(last.at) };
          break;
        }
        if (last.height > before) blocks += 1;
        if (stuck !== null || Date.now() - from >= sliceMs) break;
      }
      // At the node's own tip the node's ledger is held to the replay's figures, whether or
      // not anyone asks before the next block comes.
      if (drift === null && broken === null && stuck === null && !closed && last.status !== 'mismatch' && last.height === node.height) {
        try {
          if (hex(Buffer.from(node.tip.id)) === last.tip && !ledgerAgrees(last)) drift = { at: last.height, id: last.tip };
        } catch {
          // (The tip or the ledger could not be read: no figure is judged by it.)
        }
      }
    } finally {
      timing.blocks += blocks;
      busy = false;
    }
    return blocks;
  }

  // What the answer is worked out from: the chain (its tip) and the replay (its result, what
  // broke it, what stopped it, the pool's catching up). null where the tip cannot be read.
  const keyNow = () => {
    let tipId = null;
    try {
      tipId = hex(Buffer.from(node.tip.id));
    } catch {
      tipId = null;
    }
    return { tipId, key: [node.height, tipId, last, broken, drift, stuck, ready()] };
  };
  const fresh = (key) => memo !== null && memo.key.every((v, i) => v === key[i]);
  // Work the answer out for this key, and keep it (an answer from a read that failed is not
  // kept: the next ask reads again; one that found a ledger mismatch is not kept under the key
  // it was asked with).
  const workOut = (tipId, key) => {
    const failed = unreads;
    const out = answer();
    memo = tipId === null || unreads !== failed || drift !== key[4] ? null : { key, out };
    return out;
  };
  // The pool works the answer out where the chain or the replay has moved, on its own budget.
  function refresh() {
    if (closed) return;
    try {
      const { tipId, key } = keyNow();
      if (tipId !== null && fresh(key)) return;
      ownSpend(() => workOut(tipId, key));
    } catch {
      // (What could not be worked out now is worked out at the next look, or by the next ask.)
    }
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
    answerTimer = setInterval(refresh, answerEveryMs);
    answerTimer.unref?.();
  }

  return {
    // A step of the replay is on its way: its thread hashes on the addon's threads.
    get stepping() {
      return stepping;
    },
    tick,
    threaded: stepper.threaded,
    // The replay's thread, or null where it has none (for one who must end it, and tests).
    get thread() {
      return stepper.thread;
    },
    get timing() {
      return { ...timing };
    },
    // The figures as they are given out: the answer the pool worked out for the chain and the
    // replay as they are now, with no work. The answer changes only with the chain (its tip)
    // or the replay (its result, what broke it, what stopped it, the pool's catching up): the
    // pool works it out once for each, on its own budget, however many ask (refresh()).
    // spend(read): runs one chain read of an answer not worked out yet for the chain as it is
    // now (a tip that came since the pool last looked, or a chain that cannot be read, when no
    // answer is kept), or throws for one it has no time for, and the answer with it: the stats
    // service gives each read one request's share of the explorer's budget, so that such asks
    // are bounded too, and never take the pool's own.
    read(spend = plain) {
      const { tipId, key } = keyNow();
      if (tipId !== null && fresh(key)) return memo.out;
      reader = spend;
      try {
        return workOut(tipId, key);
      } finally {
        reader = plain;
      }
    },
    // Work the answer out now, where the chain or the replay moved (on the pool's own budget).
    refresh,
    close() {
      closed = true;
      if (timer !== null) clearTimeout(timer);
      if (answerTimer !== null) clearInterval(answerTimer);
      return stepper.close();
    },
  };

  function answer() {
    const tipHeight = node.height;
    // After a reorg the replay starts again from genesis: until it is back, the figures of
    // the newest block it reached that the chain still holds are given, with that height. A
    // head that could not be read is not the chain leaving that block: the chain was not read.
    let shown = last;
    let heldUnread = false;
    if (broken === null) {
      for (let i = held.length - 1; i >= 0; i--) {
        const r = held[i];
        if (r.height <= last.height) break;
        if (r.height > tipHeight) continue;
        const id = headAt(r.height);
        if (id === UNREAD || id === r.tip) {
          shown = r;
          heldUnread = id === UNREAD;
          break;
        }
      }
    }
    const out = { ok: true, ...head, status: 'pending', height: shown.height, tip: shown.tip, tipHeight };
    for (const k of SUPPLY_FIELDS) out[k] = shown.fields[k].toString();
    out.difference = null;
    out.proofsChecked = shown.proofsChecked.map((run) => [...run]);
    out.proofsUnchecked = shown.proofsUnchecked.map((run) => [...run]);
    // A mismatch speaks only while the chain holds the block that broke the rule; once it is
    // left, the replay goes again at its next tick, and until then the figures are pending.
    // A head that could not be read says only that: the chain was not read (chain_unread).
    if (broken !== null) {
      const id = headAt(broken.at);
      if (id === broken.id) return { ...out, status: 'mismatch', at: broken.at };
      return { ...out, reason: id === UNREAD ? 'chain_unread' : 'branch_left' };
    }
    // The chain left the block that broke a rule, and the replay is going again (a reset on
    // its way): the figures before that block are pending as above, never a mismatch with no
    // block named.
    if (shown.status === 'mismatch') return { ...out, reason: 'branch_left' };
    // A ledger mismatch is said in the same way, for as long as the chain holds its block.
    if (drift !== null) {
      const id = headAt(drift.at);
      if (id === drift.id) return { ...out, status: 'mismatch', at: drift.at };
      if (id === UNREAD) return { ...out, reason: 'chain_unread' };
    }
    // A pool short of the node it follows holds an old chain: its figures are of no use as
    // today's, whatever else holds the replay up.
    if (!ready()) return { ...out, reason: 'pool_behind' };
    if (heldUnread) return { ...out, reason: 'chain_unread' };
    const short = tipHeight - shown.height;
    // The figures speak for the chain only while the block they were checked to is still on
    // it, at any distance from the tip: after a reorg they are of the branch that was left
    // (one above the tip is on no chain the node holds). That is said first, even while the
    // replay cannot go on: the figures are of no chain the node holds.
    if (short < 0) return { ...out, reason: 'branch_left' };
    if (short > 0 && shown.height > 0) {
      const id = idAt(shown.height);
      if (id === null) return { ...out, reason: 'chain_unread' };
      if (id !== shown.tip) return { ...out, reason: 'branch_left' };
    }
    if (short === 0 && shown.tip !== hex(node.tip.id)) return { ...out, reason: 'branch_left' };
    if (stuck !== null) return { ...out, reason: stuck };
    if (short > SUPPLY_LAG_BLOCKS) return { ...out, reason: 'replay_behind' };
    if (short === 0) {
      // At the node's own tip the two ledgers hold the same chain: the node's must agree on
      // lockedShe and lockedReturnMinted. Only these two are held to the node's; the other
      // figures are the replay's own. A disagreement is kept (drift), so the next block does
      // not make these figures verified.
      if (!ledgerAgrees(shown)) {
        drift = { at: shown.height, id: shown.tip };
        return { ...out, status: 'mismatch', at: shown.height };
      }
    }
    return { ...out, status: shown.status, difference: '0' };
  }
}
