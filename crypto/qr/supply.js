// The Public Supply Audit (whitepaper section 6; roadmap R69; Owner ruling SY-4 B, C-939): a
// replay of the chain from genesis that checks every block against the supply rules and
// publishes the figures as plain fields. No consensus change: nothing here is committed in a
// block. A node replays its own chain (QNode.supplyAudit) and a tool replays blocks any node
// serves (auditSupply); each compares the figures it worked out with those it was shown.
//
// The replay is a ledger, share DAG and payout of its own, built from the network's settings
// alone, that takes every block as a node takes it: share hashes checked again, and the proofs
// of every block whose body still has them. A body without its proofs (dropped 1,000 blocks
// down) is taken on its header's work, as a node takes it, and its proofs are not checked: the
// audit names the heights it checked proofs for and those it did not, and is never 'verified'
// while there is one of the latter ('unproven'). Each figure is worked out here a second time,
// apart from the payout, and held to the block:
//   pot        the schedule (potRho of the block's step);
//   hashBonus  the hash bonus per unit of work, stepped here by each ended epoch's ballot,
//              times the work of the shares the block commits for the first time, found here
//              from the block itself: the tiers of the shares it carries and of the block
//              before's own header share, none of them counted before (the replay keeps the ids
//              it has counted, for as long as a share can be committed);
//   penalty    sizePenalty of the block's counted bytes against the median of the sizes before;
//   released   the parts of earlier penalties this replay scheduled for this height;
//   levy       the levies the block's transactions show (each transaction's public fee);
//   total      pot + hashBonus + levy - penalty + released, paid as credit; every rho of it is
//              held as share credit still pending or as credit matured into the claim tree, so
//              the two together are the credit paid at every block;
//   reserve    the locked return minted, claim by claim, never more than the full periods held
//              permit. A period's room, by unit, is the locks that held it in full: those live
//              as it ended less those whose terms (the ledger's, as each lock was made) start
//              after it. Which lock claims is private, and a lock behind names the last period
//              that ended once for each period it held, so within an epoch the claims naming a
//              period or one before it are held to the room of those periods; each claim mints
//              one period's return of its unit at its epoch's rate;
//   locks      the SHE put into locks, from the locks each lock transaction makes and each
//              withdrawal ends, equal to the ledger's and never more than circulating supply.
// circulating = pot emitted + hash bonus emitted - penalty still carried + locked return minted
// - burned + the genesis allocation, when this network has one. It equals the credit paid less
// the levies (existing coin moved) plus the locked return minted plus that allocation: the
// supply identity, checked both ways at every block. Burned is 0: no transaction burns SHE
// (Owner ruling SY-20, C-963).
//
// The replay works each figure out with the node's own rule code (the ledger, the DAG and the
// payout, and potRho, sizePenalty, releaseParts, stepHashBonus, periodReturnRho), so it finds a
// chain, a store or a node that drifted from those rules; a fault in a rule both share it cannot
// find, and the fixed vectors beside its tests (qr_supply_audit_node) are for that.
import { QLedger } from './ledger.js';
import { QPayout, potRho, sizePenalty, releaseParts } from './payout.js';
import { ShareDag, decodeCoinbase, tierWork, SHARE_VALID_BLOCKS } from './share_dag.js';
import { bitsRuleOf } from './difficulty.js';
import { blockTxs, prunedTxs, headerId, genesisAllocation, genesisAllocRho } from './block.js';
import { sizeMedian, lockUnitRho, RESERVE_LOCK_UNITS } from './params.js';
import { stepHashBonus, periodReturnRho, RESERVE_PERIODS } from './reserve.js';
import { QLOCK_KIND } from './lock.js';
import { QRESERVE_KIND } from './reserve_tx.js';
import { QBATCH_KIND } from './batch.js';
import { noVerdict } from './verdict.js';

export const SUPPLY_STATUSES = Object.freeze(['verified', 'unproven', 'mismatch', 'pending', 'unverifiable']);
// Why an audit is pending, each a fixed code (nothing a store or a peer said is passed on): the
// next block was not there, or fetching it failed, or it came without its delivery ciphertexts;
// or the audit ran out of its time or memory budget (QNode.supplyAudit, auditSupply); or the
// replay could not judge the next block (no_verdict: its own hash failed, a verifier gave no
// verdict, or the header is ahead of its clock; which of them is never published).
export const SUPPLY_PENDING_REASONS = Object.freeze(['no_block', 'fetch_failed', 'lean_body', 'time_budget', 'memory_budget', 'no_verdict']);
// The published fields, in rho, beside the network, the height and the status.
export const SUPPLY_FIELDS = Object.freeze(['circulating', 'potEmitted', 'hashBonusEmitted', 'lockedShe', 'lockedReturnAccrued', 'lockedReturnMinted', 'burned']);

const hex = (b) => b.toString('hex');
// A figure as published: a bigint, or the same as a plain decimal string (JSON has no bigint),
// with no sign, no leading zero and nothing else. Anything else is no figure (null): a JSON
// number cannot hold every figure, so none is taken.
const figure = (v) => (typeof v === 'bigint' ? v : typeof v === 'string' && /^(0|[1-9][0-9]*)$/.test(v) ? BigInt(v) : null);
const coinbaseOf = (c) => (Buffer.isBuffer(c) ? decodeCoinbase(c) : c);

// The network a replay is bound to: its book and genesis, and the settings a node of it is
// built with (QNode). name: the network's name, as published beside the figures.
function chainParts(network) {
  const { book, genesis, reserve, verifiers = {}, proofBytes, proofWire = (p) => p, shareHash } = network;
  // The same opening note a node starts from, so a replay's note root matches the chain.
  // (From the pay code, or the note itself where the genesis is pinned: QNode's two forms.)
  const alloc = genesisAllocation(network);
  const note = alloc?.cm ?? network.genesisNote ?? null;
  const ledger = new QLedger({ ...verifiers, proofBytes, book, reserve, genesisNote: note });
  // The replay takes blocks long past: no block is ahead of its clock.
  const dag = new ShareDag({ book, genesis, shareHash, bitsRule: bitsRuleOf(genesis), now: () => 2n ** 63n });
  const payout = new QPayout({ ledger, dag, proofWire });
  return { ledger, dag, payout, alloc: alloc?.value ?? (note === null ? 0n : genesisAllocRho(network.name)) };
}

// The levies a block's transactions pay: existing SHE moved to the block's credit, no new coin.
function levyOf(txs) {
  return txs.reduce((sum, tx) => sum + (tx.kind === QBATCH_KIND ? tx.txs.reduce((s, one) => s + one.fee, 0n) : tx.fee), 0n);
}

// The locks a block's transactions make and end, by unit.
function lockMoves(txs) {
  const made = RESERVE_LOCK_UNITS.map(() => 0n);
  const ended = RESERVE_LOCK_UNITS.map(() => 0n);
  for (const tx of txs) {
    if (tx?.kind === QLOCK_KIND) made[tx.unit] += BigInt(tx.locks);
    if (tx?.kind === QRESERVE_KIND && tx.mode === 'withdraw') ended[tx.unit] += 1n;
  }
  return { made, ended };
}

// Replay the chain from genesis to `height` and check every block. fetch(h): the block at
// height h as a node stores it ({ header, coinbase, template, shares, body }, QNode.block), or
// null when it cannot be had. Returns { status, height, tip, fields, proofsChecked,
// proofsUnchecked } where height is the last block replayed and checked, tip its id (hex; the
// genesis id at height 0), and the two lists are the runs of heights
// ([from, to]) up to there whose proofs were checked again and whose were not (bodies without
// their proofs). 'verified' when every block passed with its proofs checked; 'unproven' when every
// block passed but some proofs were not checked; with 'mismatch' also `at` (the block) and
// `check` (the figure that differs, or the block's refusal), and with 'pending' the replay
// stopped at `height` because the next block could not be had, or was of a form it cannot check
// (a body without its delivery ciphertexts as well), or could not be judged (no_verdict, with
// the refusal in `refused`).
export function replaySupply({ network, fetch, height }) {
  if (!network || typeof fetch !== 'function' || !Number.isSafeInteger(height) || height < 0) throw new Error('qr_supply');
  const replay = supplyReplay(network);
  while (replay.height < height) {
    const stopped = replay.step(fetch);
    if (stopped) return stopped;
  }
  return replay.result();
}

// The same replay, a block at a time, so that whoever runs it can stop between blocks and go on
// later (QNode.supplyAudit runs it in slices off its serving work, and auditSupply in bounded
// steps; each keeps it from one call to the next only while it is stopped short of where it is
// going, and lets it go once it is done). step(fetch) takes block height + 1: null when it holds, else the result the replay
// stops with. A block that cannot be had leaves the replay where it was, to be stepped again;
// one that breaks a rule ends it, and every later step gives that result again. result(): the
// result to the height reached; pending(reason): the same, as pending for that reason.
export function supplyReplay(network) {
  if (!network) throw new Error('qr_supply');
  const { ledger, payout, alloc } = chainParts(network);
  const { proofFromWire = (p) => p } = network;
  const epochBlocks = ledger.reserve.epochBlocks;
  const periodBlocks = epochBlocks / RESERVE_PERIODS;
  const sum = { pot: 0n, hashBonus: 0n, levy: 0n, paid: 0n };
  // Penalty parts still to come, by the height that pays them.
  const due = new Map();
  let bonusRate = payout.hashBonusRho;
  let bonusEpoch = ledger.nextEpoch();
  // The Reserve: the locks made, by the period their terms start (global index) and unit, until
  // that period has ended; each epoch's ended periods, the locks that held each in full by unit;
  // the claims naming each, by unit; the sum of the periods' room (the locked return accrued);
  // and the SHE in locks.
  const startsAfter = new Map();
  const heldBy = new Map();
  const claimedBy = new Map();
  const units = () => RESERVE_LOCK_UNITS.map(() => 0n);
  const rows = (map, epoch) => map.get(epoch) ?? map.set(epoch, []).get(epoch);
  let accrued = 0n;
  let lockedShe = 0n;
  // The shares counted, by the height that counted them: a share names a block at most
  // SHARE_VALID_BLOCKS back as its parent, so none older can be committed again. And the share
  // of the block before, which the next block commits.
  const counted = new Map();
  const countedIds = new Set();
  let before1 = null;
  const carried = () => [...due.values()].reduce((a, b) => a + b, 0n);
  const fields = () => {
    const minted = ledger.reserveMinted;
    return {
      circulating: sum.pot + sum.hashBonus - carried() + minted + alloc,
      potEmitted: sum.pot,
      hashBonusEmitted: sum.hashBonus,
      lockedShe,
      lockedReturnAccrued: accrued,
      lockedReturnMinted: minted,
      burned: 0n,
    };
  };
  // The runs of heights whose proofs were checked again, and whose were not.
  const proofs = { checked: [], unchecked: [] };
  const mark = (h, checked) => {
    const runs = checked ? proofs.checked : proofs.unchecked;
    const last = runs[runs.length - 1];
    if (last && last[1] === h - 1) last[1] = h;
    else runs.push([h, h]);
  };
  // The id of the last block taken whole, genesis before any: the figures are of the chain to it.
  let tip = network.genesis.id;
  const result = (status, done, more = {}) => ({ status, height: done, tip: hex(tip), ...more, fields: fields(), proofsChecked: proofs.checked.map((r) => [...r]), proofsUnchecked: proofs.unchecked.map((r) => [...r]) });
  // The height replayed, and the result a broken rule ended the replay with. A block that breaks
  // a rule is named in `at`; the result is of the chain to the block before it, height, tip and
  // figures alike (`was`: the figures taken before the block was applied).
  let done = 0;
  let broken = null;
  let was = null;
  const stop = (check) => {
    broken = { ...result('mismatch', done, { at: done + 1, check }), fields: was };
    return broken;
  };

  const step = (fetch) => {
    if (typeof fetch !== 'function') throw new Error('qr_supply');
    if (broken) return broken;
    const h = done + 1;
    was = fields();
    // A block that cannot be had leaves the audit pending, with why: no answer is given for it.
    let stored;
    let missing = 'no_block';
    try {
      stored = fetch(h);
    } catch {
      stored = null;
      missing = 'fetch_failed';
    }
    if (!stored) return result('pending', h - 1, { reason: missing });
    // A body without its delivery ciphertexts too cannot be replayed: no answer is given for it.
    if (stored.body?.deliveryRoot !== undefined) return result('pending', h - 1, { reason: 'lean_body' });
    const pruned = stored.body?.proofRoot !== undefined;
    let block;
    let txs;
    let shown;
    let levy;
    try {
      block = { header: stored.header, coinbase: Buffer.isBuffer(stored.coinbase) ? decodeCoinbase(stored.coinbase) : stored.coinbase, template: stored.template, shares: stored.shares, seats: stored.seats, next: stored.next };
      txs = pruned ? null : blockTxs(stored.body, proofFromWire);
      // What every transaction shows in public, from a whole body or one without its proofs.
      shown = pruned ? prunedTxs(stored.body) : txs;
      levy = levyOf(shown);
    } catch (e) {
      return stop(`block:malformed:${e.message}`);
    }

    // The work this block commits for the first time, from the block itself.
    let firsts;
    try {
      if (!Array.isArray(stored.shares)) throw new Error('shares');
      firsts = stored.shares.map((share) => ({ id: headerId(share.header), work: tierWork(coinbaseOf(share.coinbase).tier) }));
    } catch (e) {
      return stop(`block:malformed:${e.message}`);
    }
    if (before1 !== null) firsts.push(before1);
    let newWork = 0n;
    const ids = new Set();
    for (const { id, work } of firsts) {
      const k = hex(id);
      if (countedIds.has(k) || ids.has(k)) return stop('share_repeat');
      ids.add(k);
      newWork += work;
    }

    // Before the block: the rates and the room it is checked against.
    const before = ledger.reserveEpoch();
    for (const epoch = ledger.nextEpoch(); bonusEpoch < epoch; bonusEpoch++) {
      const result = ledger.ballotResult(bonusEpoch);
      if (result === undefined) return stop('hash_bonus_ballot');
      bonusRate = stepHashBonus(bonusRate, result);
    }
    const median = sizeMedian(ledger.sizes);
    const mintedBefore = ledger.reserveMinted;

    let applied;
    try {
      applied = payout.applyBlock(txs, block, pruned ? { body: stored.body } : null);
    } catch (e) {
      return stop(`block:${e.message}`);
    }
    if (!applied.ok) {
      // A refusal that is no verdict on the block (the replay could not make a hash, a verifier
      // gave none, or a header is ahead of its clock, even at 2^64 - 1 ms: a block from the future
      // is not judged, and a server could withhold it to the same effect): no answer is given for
      // it, and the replay stays where it was, to be stepped again (`refused`: the refusal, on
      // this step's result only; no published result carries it).
      if (noVerdict(applied.reason)) return result('pending', h - 1, { reason: 'no_verdict', refused: applied.reason });
      return stop(`block:${applied.reason}`);
    }
    const t = applied.total;

    // The figures of the block, each worked out here.
    const pot = potRho(Math.floor((h - 1) / epochBlocks));
    if (t.pot !== pot) return stop('pot');
    if (t.hashBonus !== bonusRate * newWork) return stop('hash_bonus');
    if (t.penalty !== sizePenalty({ bytes: Number(stored.template.bytes), median, pot })) return stop('penalty');
    if (t.released !== (due.get(h) ?? 0n)) return stop('released');
    if (t.levy !== levy) return stop('levy');
    if (t.total !== t.pot + t.hashBonus + t.levy - t.penalty + t.released) return stop('total');
    for (const k of ids) countedIds.add(k);
    counted.set(h, ids);
    for (const k of counted.get(h - SHARE_VALID_BLOCKS - 1) ?? []) countedIds.delete(k);
    counted.delete(h - SHARE_VALID_BLOCKS - 1);
    before1 = { id: headerId(stored.header), work: tierWork(block.coinbase.tier) };
    due.delete(h);
    releaseParts(t.penalty).forEach((part, i) => {
      if (part > 0n) due.set(h + 1 + i, (due.get(h + 1 + i) ?? 0n) + part);
    });
    sum.pot += t.pot;
    sum.hashBonus += t.hashBonus;
    sum.levy += t.levy;
    sum.paid += t.total;
    // Share credit is conserved: what is pending and what has matured are every rho paid.
    let pending = 0n;
    for (const amount of payout.pending.values()) pending += amount;
    if (payout.paid !== sum.paid || pending + ledger.credited !== sum.paid) return stop('credit');

    // The Reserve. Each claim names a period that ended before this block: it is held, with the
    // claims before it, to the room of its epoch's periods.
    for (const tx of shown) {
      if (tx?.kind !== QRESERVE_KIND || tx.mode !== 'claim') continue;
      const period = Number(tx.num);
      const epoch = Math.floor(period / RESERVE_PERIODS);
      const claimed = rows(claimedBy, epoch);
      for (let j = claimed.length; j <= period % RESERVE_PERIODS; j++) claimed.push(units());
      claimed[period % RESERVE_PERIODS][tx.unit] += 1n;
      const held = rows(heldBy, epoch);
      if (claimsBeyondHeld(held.map((r) => r[tx.unit]), claimed.map((r) => r[tx.unit])) >= 0) return stop('locked_return');
    }
    // The locks this block makes start on the terms the ledger gave them.
    const moves = lockMoves(shown);
    if (moves.made.some((n) => n > 0n)) {
      const next = applied.lockTerms?.next;
      if (typeof next !== 'bigint') return stop('lock_terms');
      const row = startsAfter.get(Number(next)) ?? startsAfter.set(Number(next), units()).get(Number(next));
      moves.made.forEach((n, unit) => { row[unit] += n; });
    }
    // The period this block ends, if it ends one: its room is the locks live now less those whose
    // terms start after it (made in it, or in an epoch's last blocks for the next epoch). A lock
    // that has withdrawn did so before the period ended, and claims nothing of it.
    const after = ledger.reserveEpoch();
    const at = !before.waiting ? before : !after.waiting && after.epoch === before.epoch ? after : null;
    if (at !== null && (h - at.start) % periodBlocks === 0) {
      const j = (h - at.start) / periodBlocks - 1;
      const period = at.epoch * RESERVE_PERIODS + j;
      const bps = ledger.rateOf(at.epoch);
      if (bps === undefined) return stop('reserve_rate');
      const held = ledger.liveByUnit.map((live, unit) => [...startsAfter].reduce((n, [from, row]) => (from > period ? n - row[unit] : n), live));
      if (held.some((n) => n < 0n)) return stop('locks');
      for (const from of [...startsAfter.keys()]) if (from <= period) startsAfter.delete(from);
      const epochHeld = rows(heldBy, at.epoch);
      if (epochHeld.length !== j) return stop('reserve_period');
      epochHeld.push(held);
      accrued += held.reduce((sum, n, unit) => sum + n * periodReturnRho(lockUnitRho(unit), bps), 0n);
    }
    if (ledger.reserveMinted < mintedBefore || ledger.reserveMinted > accrued) return stop('locked_return');

    // The SHE in locks.
    const { made, ended } = moves;
    lockedShe += made.reduce((s, n, unit) => s + n * lockUnitRho(unit), 0n) - ended.reduce((s, n, unit) => s + n * lockUnitRho(unit), 0n);
    const f = fields();
    if (lockedShe !== ledger.lockedRho() || lockedShe > f.circulating) return stop('locks');
    // The supply identity, both ways.
    if (f.circulating !== sum.paid - sum.levy + ledger.reserveMinted + alloc) return stop('identity');
    mark(h, !pruned);
    tip = headerId(stored.header);
    done = h;
    return null;
  };
  return {
    get height() {
      return done;
    },
    get tip() {
      return hex(tip);
    },
    // The network it replays, as supplyHeader publishes it: its name, book (hex) and genesis id
    // (hex). A replay is of one network: two may share a genesis and differ in name and book.
    get network() {
      return typeof network.name === 'string' ? network.name : null;
    },
    get book() {
      return network.book ? hex(network.book) : null;
    },
    get genesis() {
      return hex(network.genesis.id);
    },
    // Whether a broken rule has ended it.
    get broken() {
      return broken !== null;
    },
    step,
    result: () => broken ?? result(proofs.unchecked.length === 0 ? 'verified' : 'unproven', done),
    pending: (reason) => broken ?? result('pending', done, { reason }),
  };
}

// The first period of an epoch (by index in it) where the claims naming it or an earlier period
// of the epoch are more than the locks those periods held in full, for one unit; -1 when there
// is none. held: the locks of each ended period; claimed: the claims naming each (a claim on a
// period past those ended is beyond any room). Which lock claims is private, and each claim uses
// one period of one lock, the lock's next, never after the period it names: so the claims naming
// period j or before use periods 0 to j, of locks that held them.
export function claimsBeyondHeld(held, claimed) {
  let room = 0n;
  let used = 0n;
  for (let j = 0; j < claimed.length; j++) {
    room += held[j] ?? 0n;
    used += claimed[j];
    if (used > room || (j >= held.length && claimed[j] > 0n)) return j;
  }
  return -1;
}

// Whether a replay can go on toward `height` on the chain fetch serves: the one rule
// QNode.supplyAudit keeps its own replay by and auditSupply goes on with a replay handed back by.
// false (a new one starts from genesis): there is none; a broken rule ended it (it is never gone on
// with: its holder may still hold it after the result, and the chain may have left the block it
// broke on); it is past `height`, decided by the height alone before any block is read (a fetch may
// throw past the tip it serves, as QNode.block does), so it is no use for figures at that height;
// or the chain no longer holds the block it reached (a reorg, also to a heavier branch with fewer
// blocks), or serves one there that cannot be decoded. null: the read of that block failed, which
// tells nothing of the chain; the replay is kept, and the audit is pending on that block
// (fetch_failed). true: it goes on.
export function replayHolds(replay, height, fetch) {
  if (replay === null || replay.broken || replay.height > height) return false;
  if (replay.height === 0) return true;
  let stored;
  try {
    stored = fetch(replay.height);
  } catch {
    return null;
  }
  try {
    return !!stored && hex(headerId(stored.header)) === replay.tip;
  } catch {
    return false;
  }
}

// What a node publishes beside the figures: the network it is bound to, by name, book and
// genesis id.
export function supplyHeader(network) {
  if (typeof network.name !== 'string' || network.name.length === 0) throw new Error('qr_supply_network');
  return { network: network.name, book: hex(network.book), genesis: hex(network.genesis.id) };
}

// The audit as a tool runs it: replay the blocks a node serves and compare the figures that
// node published (`published`: supplyHeader fields, height, tip, and SUPPLY_FIELDS, each a
// bigint or a plain decimal string as JSON carries it) with the replay's own. 'unverifiable'
// when the published figures are of another network than the one the tool replays (a replay
// against the wrong network gives no result); 'pending' until every block to the published
// height could be had and judged (no_verdict when the replay could not judge one); 'mismatch' at
// the first block whose figures break a rule (difference null: its figures are of the block
// before, another height than those shown), or when a published figure differs from the
// replay's by even one rho (difference: published circulating less the replay's); 'unverifiable'
// (reason 'tip') when the published figures name another block at their height than the one
// the tool replayed to, or none: they are of another branch, or bound to no block; else
// 'unproven' when some block came without its proofs, and 'verified' only when every proof was
// checked again. The heights whose proofs the tool checked are its own (proofsChecked,
// proofsUnchecked), never the node's.
//
// The tool checks in bounded steps, with the budgets QNode.supplyAudit has: it steps the replay
// a block at a time, and once it has run budgetMs by its clock (now(), Unix ms) or the heap has
// grown by more than memoryBytes (memory() reads the heap) it stops short of the published
// height as 'pending' (reason 'time_budget' or 'memory_budget'), with the figures to the height
// it reached and the replay itself as `replay`. A block it could not have (not there, failing to
// read, or without its delivery ciphertexts), or could not judge (no_verdict), leaves it pending
// with the replay too, where it was. Called again with that replay passed back, and the same
// published figures, it goes on from there; a replay already past the published height is no
// use for those figures, and one the chain served no longer holds (a reorg, also to a heavier
// branch with fewer blocks), or that a broken rule ended, is not gone on with either: a new one
// starts from genesis, as QNode.supplyAudit does (replayHolds). A budget never stops a call
// before it has taken one block; a call that cannot have or judge the next block, or read the
// one its replay reached, returns pending without moving, and the next call asks again. Once it
// is done the tool holds the replay no longer: no other result carries it.
export function auditSupply({ network, fetch, published, replay = null, budgetMs = 60_000, memoryBytes = 1024 * 1024 * 1024, memory = () => process.memoryUsage().heapUsed, now = Date.now }) {
  const head = supplyHeader(network);
  const out = (status, more = {}) => ({ ...head, status, ...more });
  if (!published || published.network !== head.network || published.book !== head.book || published.genesis !== head.genesis) return out('unverifiable', { height: published?.height ?? null });
  if (!Number.isSafeInteger(published.height) || published.height < 0) return out('unverifiable', { height: null });
  if (typeof fetch !== 'function' || typeof now !== 'function' || typeof memory !== 'function') throw new Error('qr_supply');
  // A replay handed back is of this network, name, book and genesis alike, or none at all.
  if (replay !== null && (typeof replay?.step !== 'function' || replay.network !== head.network || replay.book !== head.book || replay.genesis !== head.genesis)) throw new Error('qr_supply');
  // A replay handed back goes on only while the chain served holds it (replayHolds, the rule the
  // node keeps its own by): else a new one starts from genesis. One whose block could not be
  // read is kept, pending on that block (fetch_failed), and the next call asks again.
  const held = replayHolds(replay, published.height, fetch);
  const run = held === false ? supplyReplay(network) : replay;
  const started = now();
  const heap = memory();
  let stopped = held === null ? run.pending('fetch_failed') : null;
  while (stopped === null && run.height < published.height) {
    stopped = run.step(fetch);
    if (stopped !== null || run.height >= published.height) continue;
    if (now() - started >= budgetMs) stopped = run.pending('time_budget');
    else if (memory() - heap > memoryBytes) stopped = run.pending('memory_budget');
  }
  const result = stopped ?? run.result();
  const shown = { height: result.height, tip: result.tip, ...result.fields, proofsChecked: result.proofsChecked, proofsUnchecked: result.proofsUnchecked };
  // Stopped on a budget, on a block it could not have, or on one it could not judge, the replay
  // goes back to the tool to go on from where it stopped (it is where it was: a pending step moves
  // nothing). The reason is the fixed code alone: a refusal that is no verdict (`refused` on the
  // step) would tell this tool's hasher, verifier and clock, and is not in the result.
  if (result.status === 'pending') return out('pending', { ...shown, reason: result.reason, difference: null, replay: run });
  // A block that broke a rule: the figures are of the chain to the block before it, at another
  // height than those shown, so no difference is worked (null), as for pending.
  if (result.status === 'mismatch') return out('mismatch', { ...shown, at: result.at, check: result.check, difference: null });
  const shownCirculating = figure(published.circulating);
  const difference = shownCirculating === null ? null : shownCirculating - result.fields.circulating;
  if (published.tip !== result.tip) return out('unverifiable', { ...shown, reason: 'tip', difference: null });
  const differs = SUPPLY_FIELDS.find((k) => figure(published[k]) !== result.fields[k]);
  if (differs !== undefined) return out('mismatch', { ...shown, at: published.height, check: `published:${differs}`, difference });
  return out(result.status, { ...shown, difference: 0n });
}
