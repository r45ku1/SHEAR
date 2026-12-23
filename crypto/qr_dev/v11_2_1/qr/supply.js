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
import { createHash } from 'node:crypto';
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
import { encodeState, decodeState } from './state_codec.js';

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
// dump(): the replay's whole state as one value (Owner card C-1285 item 2; see writeDump), and
// supplyReplay(network, { from: dump }) a replay that starts from it, of the same network, and
// from then on goes as the replay that made it: after a reorg the replay goes on from a dump at
// or below the fork, not from genesis. A dump of another network or version, or one that is not
// exactly what a replay dumps (cut short, with bytes after it, a byte changed, a field left out,
// added or out of form) is refused, each by its code (SUPPLY_DUMP_REFUSALS).
export function supplyReplay(network, { from = null } = {}) {
  if (!network) throw new Error('qr_supply');
  // A dump is read before anything is built from the network: one of another network is refused
  // as such, whatever that network is.
  const d = from === null ? null : readDump(network, from);
  const { ledger, dag, payout, alloc } = chainParts(network);
  const { proofFromWire = (p) => p } = network;
  const epochBlocks = ledger.reserve.epochBlocks;
  const periodBlocks = epochBlocks / RESERVE_PERIODS;
  const sum = { pot: 0n, hashBonus: 0n, levy: 0n, paid: 0n };
  // Penalty parts still to come, by the height that pays them.
  let due = new Map();
  let bonusRate = payout.hashBonusRho;
  let bonusEpoch = ledger.nextEpoch();
  // The Reserve: the locks made, by the period their terms start (global index) and unit, until
  // that period has ended; each epoch's ended periods, the locks that held each in full by unit;
  // the claims naming each, by unit; the sum of the periods' room (the locked return accrued);
  // and the SHE in locks.
  let startsAfter = new Map();
  let heldBy = new Map();
  let claimedBy = new Map();
  const units = () => RESERVE_LOCK_UNITS.map(() => 0n);
  const rows = (map, epoch) => map.get(epoch) ?? map.set(epoch, []).get(epoch);
  let accrued = 0n;
  let lockedShe = 0n;
  // The shares counted, by the height that counted them: a share names a block at most
  // SHARE_VALID_BLOCKS back as its parent, so none older can be committed again. And the share
  // of the block before, which the next block commits.
  let counted = new Map();
  let countedIds = new Set();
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
  let proofs = { checked: [], unchecked: [] };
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

  // The replay's own state, as plain values in one order: each map by its key and the ids each
  // height counted by id, so that two replays in one state give the same bytes whatever order
  // they took it in (nothing here reads these maps in their order). Not in it: countedIds (the
  // ids of `counted`, put together again on restore), `was` (each step sets it before it reads
  // it), and what the network gives (alloc, epochBlocks, periodBlocks, proofFromWire: the head
  // names the network, and a replay is restored only with that one).
  const byKey = (map, value = (v) => v) => new Map([...map].sort((x, y) => x[0] - y[0]).map(([k, v]) => [k, value(v)]));
  const own = () => ({
    height: done,
    tip,
    sum: { pot: sum.pot, hashBonus: sum.hashBonus, levy: sum.levy, paid: sum.paid },
    due: byKey(due),
    bonusRate,
    bonusEpoch,
    startsAfter: byKey(startsAfter),
    heldBy: byKey(heldBy),
    claimedBy: byKey(claimedBy),
    accrued,
    lockedShe,
    counted: byKey(counted, (ids) => [...ids].sort()),
    before1,
    proofs: { checked: proofs.checked, unchecked: proofs.unchecked },
  });
  // A replay a broken rule ended is not dumped: it is never gone on with (replayHolds).
  const dump = () => {
    if (broken) throw new Error('qr_supply_dump_broken');
    return writeDump(network, { ledger: ledger.dump(), dag: dag.dump(), payout: payout.dump(), replay: own() });
  };
  if (d !== null) {
    // Each section holds exactly the fields the same section of a fresh replay has.
    const fresh = { ledger: ledger.dump(), dag: dag.dump(), payout: payout.dump(), replay: own() };
    for (const name of DUMP_SECTIONS) {
      if (!isRecord(d[name], Object.keys(fresh[name]).filter((k) => fresh[name][k] !== undefined))) throw new Error('qr_supply_dump_form');
    }
    try {
      ledger.load(d.ledger);
      dag.load(d.dag);
      payout.load(d.payout);
    } catch {
      throw new Error('qr_supply_dump_form');
    }
    const r = d.replay;
    if (!ownForm(r, ledger.height, dag.tip.id)) throw new Error('qr_supply_dump_form');
    done = r.height;
    tip = r.tip;
    Object.assign(sum, r.sum);
    due = r.due;
    bonusRate = r.bonusRate;
    bonusEpoch = r.bonusEpoch;
    startsAfter = r.startsAfter;
    heldBy = r.heldBy;
    claimedBy = r.claimedBy;
    accrued = r.accrued;
    lockedShe = r.lockedShe;
    counted = new Map([...r.counted].map(([k, ids]) => [k, new Set(ids)]));
    countedIds = new Set([...counted.values()].flatMap((ids) => [...ids]));
    before1 = r.before1;
    proofs = r.proofs;
    // The one form of this state: a dump that is not the bytes this replay dumps is refused.
    if (!dump().equals(from)) throw new Error('qr_supply_dump_form');
  }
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
    dump,
    result: () => broken ?? result(proofs.unchecked.length === 0 ? 'verified' : 'unproven', done),
    pending: (reason) => broken ?? result('pending', done, { reason }),
  };
}

// A replay's dump (Owner card C-1285 item 2): one value, a head line and four sections. The head
// is JSON in one form (these keys in this order, no space): the form's name (magic), its version,
// the network's name, book (hex) and genesis id (hex), and for each section, in this order, its
// name, its length in bytes and its SHA-256 (hex). Then the sections, each a value as
// state_codec.js writes it: the ledger, the share DAG and the payout as each dumps itself (the
// node's own dumpState, with their maps and sets in the order they hold them, which is part of
// their state), and the replay's own state (supplyReplay's own()). Nothing in it is defaulted:
// every field of every section is there, of its form, and the dump is exactly the bytes the
// restored replay dumps again. Its size is the node state's (the ledger's spent nullifiers and
// block sizes grow with the chain) and the replay's own, which is bounded but for the Reserve
// rows (one row of units for each period ended) and the runs of proofs checked and not.
export const SUPPLY_DUMP_MAGIC = 'shear-supply-replay';
export const SUPPLY_DUMP_VERSION = 1;
// Why a dump is refused, each a fixed code: not a dump in its one form (also a field left out,
// added or out of form), of another form, of another version, of another network, cut short or
// with bytes after it, a section whose bytes are not those its head names; and a replay a broken
// rule ended, which is not dumped.
export const SUPPLY_DUMP_REFUSALS = Object.freeze(['form', 'magic', 'version', 'network', 'length', 'digest', 'broken'].map((c) => `qr_supply_dump_${c}`));
const DUMP_SECTIONS = Object.freeze(['ledger', 'dag', 'payout', 'replay']);
const DUMP_HEAD_KEYS = Object.freeze(['magic', 'version', 'network', 'book', 'genesis', 'sections']);
const OWN_KEYS = Object.freeze(['height', 'tip', 'sum', 'due', 'bonusRate', 'bonusEpoch', 'startsAfter', 'heldBy', 'claimedBy', 'accrued', 'lockedShe', 'counted', 'before1', 'proofs']);
const sha256 = (b) => createHash('sha256').update(b).digest('hex');
const refuse = (why) => new Error(`qr_supply_dump_${why}`);

function dumpHead(network) {
  if (typeof network.name !== 'string' || network.name.length === 0 || !Buffer.isBuffer(network.book)) throw refuse('network');
  return { magic: SUPPLY_DUMP_MAGIC, version: SUPPLY_DUMP_VERSION, network: network.name, book: hex(network.book), genesis: hex(network.genesis.id) };
}

function writeDump(network, values) {
  const bodies = DUMP_SECTIONS.map((name) => encodeState(values[name]));
  const head = { ...dumpHead(network), sections: DUMP_SECTIONS.map((name, i) => [name, bodies[i].length, sha256(bodies[i])]) };
  return Buffer.concat([Buffer.from(`${JSON.stringify(head)}\n`, 'utf8'), ...bodies]);
}

// A plain record with exactly these keys.
const isRecord = (v, keys) => v !== null && typeof v === 'object' && Object.getPrototypeOf(v) === Object.prototype
  && Object.keys(v).length === keys.length && keys.every((k) => Object.hasOwn(v, k));

// The sections of a dump of this network, decoded; else refused by its code.
function readDump(network, bytes) {
  if (!Buffer.isBuffer(bytes)) throw refuse('form');
  const cut = bytes.indexOf(0x0a);
  if (cut < 0) throw refuse('form');
  let head;
  try {
    head = JSON.parse(bytes.subarray(0, cut).toString('utf8'));
  } catch {
    throw refuse('form');
  }
  if (head === null || typeof head !== 'object' || Array.isArray(head)) throw refuse('form');
  if (head.magic !== SUPPLY_DUMP_MAGIC) throw refuse('magic');
  if (head.version !== SUPPLY_DUMP_VERSION) throw refuse('version');
  const want = dumpHead(network);
  if (head.network !== want.network || head.book !== want.book || head.genesis !== want.genesis) throw refuse('network');
  const { sections } = head;
  const ok = isRecord(head, DUMP_HEAD_KEYS) && Array.isArray(sections) && sections.length === DUMP_SECTIONS.length
    && sections.every((s, i) => Array.isArray(s) && s.length === 3 && s[0] === DUMP_SECTIONS[i] && Number.isSafeInteger(s[1]) && s[1] >= 0 && typeof s[2] === 'string' && /^[0-9a-f]{64}$/.test(s[2]));
  if (!ok || !Buffer.from(JSON.stringify({ ...want, sections }), 'utf8').equals(bytes.subarray(0, cut))) throw refuse('form');
  if (bytes.length - cut - 1 !== sections.reduce((n, s) => n + s[1], 0)) throw refuse('length');
  const values = {};
  let at = cut + 1;
  for (const [name, length, digest] of sections) {
    const body = bytes.subarray(at, at + length);
    at += length;
    if (sha256(body) !== digest) throw refuse('digest');
    let value;
    try {
      value = decodeState(body);
    } catch {
      throw refuse('form');
    }
    values[name] = value;
  }
  return values;
}

const isCount = (v) => typeof v === 'bigint' && v >= 0n;
const isIndex = (v) => Number.isSafeInteger(v) && v >= 0;
const isUnits = (v) => Array.isArray(v) && v.length === RESERVE_LOCK_UNITS.length && v.every(isCount);
const isPeriods = (v) => Array.isArray(v) && v.length <= RESERVE_PERIODS && v.every(isUnits);
// A map in ascending order of its keys, each key and value of its form.
const mapOf = (map, key, value) => map instanceof Map && [...map].every(([k, v], i, all) => key(k) && value(v) && (i === 0 || all[i - 1][0] < k));

// The runs of heights whose proofs were checked and whose were not: each run [from, to] within
// 1 to `height`, the runs of one list apart (a run next to the one before it is that run), and
// the two lists together each height from 1 to `height` once.
function runsCover({ checked, unchecked }, height) {
  const runs = [];
  for (const list of [checked, unchecked]) {
    if (!Array.isArray(list)) return false;
    for (let i = 0; i < list.length; i++) {
      const run = list[i];
      if (!Array.isArray(run) || run.length !== 2 || !Number.isSafeInteger(run[0]) || !Number.isSafeInteger(run[1]) || run[0] < 1 || run[1] < run[0]) return false;
      if (i > 0 && run[0] <= list[i - 1][1] + 1) return false;
      runs.push(run);
    }
  }
  runs.sort((x, y) => x[0] - y[0]);
  let next = 1;
  for (const [a, b] of runs) {
    if (a !== next) return false;
    next = b + 1;
  }
  return next === height + 1;
}

// The replay's own state as a dump holds it, every field of its form, at the height and tip of
// the ledger and the DAG it was dumped with.
function ownForm(r, height, tipId) {
  if (!isRecord(r, OWN_KEYS) || r.height !== height || !isIndex(r.height)) return false;
  if (!Buffer.isBuffer(r.tip) || !r.tip.equals(tipId)) return false;
  if (!isRecord(r.sum, ['pot', 'hashBonus', 'levy', 'paid']) || !Object.values(r.sum).every(isCount)) return false;
  if (!mapOf(r.due, (k) => Number.isSafeInteger(k) && k > height, (v) => typeof v === 'bigint' && v > 0n)) return false;
  if (!isCount(r.bonusRate) || !isIndex(r.bonusEpoch) || !isCount(r.accrued) || !isCount(r.lockedShe)) return false;
  if (!mapOf(r.startsAfter, isIndex, isUnits) || !mapOf(r.heldBy, isIndex, isPeriods) || !mapOf(r.claimedBy, isIndex, isPeriods)) return false;
  // The ids each of the last SHARE_VALID_BLOCKS + 1 heights counted, in order of id, none twice.
  const idText = new RegExp(`^[0-9a-f]{${2 * r.tip.length}}$`);
  const heights = [];
  for (let k = Math.max(1, height - SHARE_VALID_BLOCKS); k <= height; k++) heights.push(k);
  if (!mapOf(r.counted, isIndex, (ids) => Array.isArray(ids) && ids.every((x, i) => typeof x === 'string' && idText.test(x) && (i === 0 || ids[i - 1] < x)))) return false;
  if (r.counted.size !== heights.length || ![...r.counted.keys()].every((k, i) => k === heights[i])) return false;
  const ids = [...r.counted.values()].flat();
  if (new Set(ids).size !== ids.length) return false;
  // The share the next block commits: none before the first block, else the tip's own header.
  if (height === 0 ? r.before1 !== null : !(isRecord(r.before1, ['id', 'work']) && Buffer.isBuffer(r.before1.id) && r.before1.id.equals(r.tip) && typeof r.before1.work === 'bigint' && r.before1.work > 0n)) return false;
  return isRecord(r.proofs, ['checked', 'unchecked']) && runsCover(r.proofs, height);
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
