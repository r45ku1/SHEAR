// Quantum-resistant coin rules: the ledger a node keeps (docs/qr/QR-DESIGN.md, sections 4 and 8).
// The note tree, the spent set of nullifiers, and the window of roots a spend may anchor to.
import { NoteTree } from './tree.js';
import { DIGEST_LEN, need48, U64_MAX } from './suite.js';
import { publicInputs, encodeCore, txBytes, byteLength } from './tx.js';
import { QLOCK_KIND, lockPublicInputs, lockTxBytes } from './lock.js';
import { QBATCH_KIND, batchPublicInputs, batchBytes } from './batch.js';
import { QCLAIM_KIND, claimPublicInputs, claimTxBytes, claimLeaf } from './dins.js';
import { QRESERVE_KIND, QRESERVE_CHOICES, reservePublicInputs, reserveTxBytes, encodeReserveCore, firstLockLeaf } from './reserve_tx.js';
import {
  RESERVE_PERIODS, BALLOTS_PER_LOCK, reserveClock, lockTerms, reserveRateRule, reserveRateOk, periodReturnRho, tallyBallot,
} from './reserve.js';
import {
  LEVY_FLOOR_RHO, LEVY_CAP_RHO, freshBlockBytesOk, RESERVE_LOCK_UNITS, RESERVE_LOCK_VOTES, lockUnitRho, QR_REGTEST_BOOK, MAX_FRESH_BLOCK_BYTES, SIZE_GROWTH, sizeMedian,
} from './params.js';

// The anchor rule (whitepaper lines 127-129; the same rule as crypto/admit_v3.js): a spend in the
// block at height H anchors to the tree root after the block at height h, where h is a multiple
// of ANCHOR_STEP and H - h is ANCHOR_MIN_DEPTH to ANCHOR_MAX_DEPTH. Height 0 is the empty tree.
export const ANCHOR_STEP = 8;
export const ANCHOR_MIN_DEPTH = 9;
export const ANCHOR_MAX_DEPTH = 73;

// The anchor heights a block at height H may use, newest first.
export function anchorHeights(H) {
  if (!Number.isSafeInteger(H) || H < 1) throw new Error('qr_height');
  const out = [];
  const newest = Math.floor((H - ANCHOR_MIN_DEPTH) / ANCHOR_STEP) * ANCHOR_STEP;
  for (let h = newest; h >= 0 && H - h <= ANCHOR_MAX_DEPTH; h -= ANCHOR_STEP) out.push(h);
  return out;
}

// The claim rule (Owner rulings C-1254, C-1256): what a miner earned is not kept waiting to be
// claimed. A claim in the block at height H may name the claim-tree root that any of the last
// ANCHOR_MAX_DEPTH blocks left: height H - 1, one confirmation, to H - ANCHOR_MAX_DEPTH. Only
// the claim tree has this rule. The note a claim makes is spent as any note is, on the note
// tree under the anchor rule above, which stays a rule of the chain.
export function freshHeights(H) {
  if (!Number.isSafeInteger(H) || H < 1) throw new Error('qr_height');
  const out = [];
  for (let h = H - 1; h >= 0 && H - h <= ANCHOR_MAX_DEPTH; h--) out.push(h);
  return out;
}

// What stands in for a verifier's answer where a body has dropped its proofs (QLedger.check).
const PRUNED = Object.freeze({ ok: true });
// What QLedger.check is told for a transaction a mempool holds (checkBlock `held`): its proof is
// there and passed here at the state the mempool's walk sees, so every rule is checked and the
// proof is not.
const HELD = Symbol('held');

// Every byte a block's transactions carry. Shares and their credit take no space in a block
// (whitepaper section 5). Null when a transaction has a part with no length.
const BYTES = { [QLOCK_KIND]: lockTxBytes, [QBATCH_KIND]: batchBytes, [QCLAIM_KIND]: claimTxBytes, [QRESERVE_KIND]: reserveTxBytes };
export function blockBytes(txs, proofBytes = byteLength) {
  let total = 0;
  for (const tx of txs) {
    const n = (Object.hasOwn(BYTES, tx?.kind) ? BYTES[tx.kind] : txBytes)(tx, proofBytes);
    if (n === null) return null;
    total += n;
  }
  return total;
}

// The mark of a clear-witness verifier (the developer network's test kit): a function that
// carries it takes the witness itself as the proof. A ledger refuses one on any book but the
// developer network's.
export const CLEAR_WITNESS = Symbol.for('shear.qr.clear-witness-verifier');

// The marks of the real thing. On every book but the developer network's a ledger takes only
// verifiers, and a proofBytes, that carry REAL_VERIFIER, all five of them, and a share DAG
// only a proof of work that carries REAL_POW. binius.js puts the first on the Binius64
// verifiers it makes and pow.js the second on ShearHash; nothing else does. These are not
// registered symbols: code that does not import them from here cannot make them. So a network
// is not merely closed to the marked test stand-ins: it is open to nothing but the real ones.
export const REAL_VERIFIER = Symbol('shear.qr.real-verifier');
export const REAL_POW = Symbol('shear.qr.real-pow');
// A proof-of-work hash that keeps hashes it has made marks, under this, the same hash made
// without them. A node goes that way where a check is to cost what it costs a node that never
// saw the header (QNode.verifyAnew).
export const HASH_ANEW = Symbol('shear.qr.hash-anew');
// A proof-of-work hash that can make several headers' hashes at once, on more than one core,
// marks under this a function of a list of headers that makes them and keeps them, so that
// the hash itself gives each again at no cost. It returns how many it made. It gives no hash
// to its caller: a check reads a hash from the hash itself, so what this makes is the hash's
// own and a check is the same with it and without it (share_dag.js, SHARE_AHEAD).
export const HASH_AHEAD = Symbol('shear.qr.hash-ahead');
// The same way, not waited for (pow.js shearHashPowLater): a function of a list of headers and
// the most threads to use, giving a promise of how many hashes were made, with stop(). For a
// node that makes the hashes of a sync off its one thread (QNode.hashesAhead).
export const HASH_AHEAD_LATER = Symbol('shear.qr.hash-ahead-later');
// Work of this program that runs beside its one thread, for as long as it runs: one entry for
// each piece (a verifier process that checks proofs ahead, binius.js). A hash that is timed
// (pow.js hashAnew, the stem's rule) is made another way while there is any, so that what it
// tells does not depend on the node's own work beside it.
export const BESIDE = new Set();
// A hash with a several-core way marks under this a function of a list of headers that gives
// back what that way made for them and no one has asked the hash for since: it keeps those
// no longer. It returns how many it gave back. A list that is refused part way has headers
// that were hashed ahead and never checked; kept, they would be given at no cost the next
// time, and the time would tell that this node had seen them.
export const HASH_AHEAD_DROP = Symbol('shear.qr.hash-ahead-drop');

// The kinds a block item may name (R43). A plain spend names none; every spend inside a batch
// is a plain spend. Anything that is not an object is left to the checks that name its fault.
const TX_KINDS = new Set([QLOCK_KIND, QBATCH_KIND, QCLAIM_KIND, QRESERVE_KIND]);
const plainSpend = (tx) => tx === null || typeof tx !== 'object' || tx.kind === undefined;
function kindKnown(tx) {
  if (plainSpend(tx)) return true;
  if (!TX_KINDS.has(tx.kind)) return false;
  return tx.kind !== QBATCH_KIND || !Array.isArray(tx.txs) || tx.txs.every(plainSpend);
}

export class QLedger {
  // verifySpend(publicInputs, proof) -> { ok, reason }. The node passes the proof verifier.
  // book: the id of the network this ledger belongs to (params.js bookId).
  // verifyLock(lockPublicInputs, proof) -> { ok, reason }: the verifier of the Reserve lock shape.
  // A ledger without one refuses every lock transaction.
  // proofBytes(proof): the proof's wire length, from the same verifier; a byte string by default.
  // verifyBatch(batchPublicInputs, proof) -> { ok, reason }: the verifier of a wallet's batch of
  // spends under one proof. A ledger without one refuses every batch.
  // verifyClaim(claimPublicInputs, proof) -> { ok, reason }: the verifier of a DINS claim. A
  // ledger without one refuses every claim.
  // verifyReserve(reservePublicInputs, proof) -> { ok, reason }: the verifier of the private
  // Reserve transaction. A ledger without one refuses every Reserve transaction.
  // reserve: the network's Reserve settings, its clock and its initial rate (reserve.js
  // reserveSettings). Required: a ledger assumes no network's settings.
  // rateRule(epoch, rate of the epoch before or null, the network's settings) -> basis points:
  // fixes each epoch's Reserve rate (reserve.js reserveRateRule by default). It is handed
  // nothing of the ballot.
  // The rates fixed so far, by epoch. Nothing outside the ledger writes them.
  #rates = [];
  #rateRule;
  // Where each Reserve epoch that has begun starts: the height of the block before its first.
  // Epoch 0 starts at block 0. Every later epoch starts with the block that holds the first
  // lock deposit mined after the epoch before it ended (owner ruling C-836).
  #starts = [0];
  // The result of each closed epoch's ballot: 'up', 'hold' or 'down'.
  #results = [];

  constructor({
    verifySpend, verifyLock, verifyBatch, verifyClaim, verifyReserve, proofBytes = byteLength, book, reserve,
    rateRule = reserveRateRule, genesisNote = null,
  } = {}) {
    if (typeof verifySpend !== 'function' || typeof proofBytes !== 'function') throw new Error('qr_ledger_verifier');
    for (const v of [verifyLock, verifyBatch, verifyClaim, verifyReserve]) if (v !== undefined && typeof v !== 'function') throw new Error('qr_ledger_verifier');
    // Refuses settings that are missing or are not a network's (reserve.js).
    reserveClock(1, reserve);
    this.reserve = reserve;
    this.verifyReserve = verifyReserve;
    if (typeof rateRule !== 'function') throw new Error('qr_reserve_rate');
    this.#rateRule = rateRule;
    this.#rates.push(reserveRateOk(rateRule(0, null, reserve)));
    // The public sum of all locked return minted by stake claims.
    this.reserveMinted = 0n;
    // The Reserve ballot of the epoch the next block is in: the locks live at any point in it
    // (those live when it began and every lock made since), and each lock's ballots under its
    // tag (how many, and the last choice). No lock exists before the first block, so epoch 0
    // opens with none. A vote counts in the epoch it is cast in, unless it is cast inside that
    // epoch's cutoff: then it counts for the next epoch's ballot (whitepaper 3.3.3 section 10,
    // C-1014, C-1017). ballotNext: that next ballot, from the first block of the cutoff (the
    // locks live then and every lock made since) until the epoch ends and it becomes the open
    // one; null before the cutoff.
    this.ballot = { epoch: 0, live: 0n, tags: new Map() };
    this.ballotNext = null;
    this.verifyLock = verifyLock;
    this.verifyBatch = verifyBatch;
    this.verifyClaim = verifyClaim;
    // DINS: the claim tree of every credited share, the share commitments seen, the claim
    // nullifiers spent, and the public sum of all credit paid.
    this.claimTree = new NoteTree();
    this.shareSeen = new Set();
    this.claimed = new Set();
    this.credited = 0n;
    this.sizes = [];
    // The Reserve's lock tree: a leaf for every slot of every lock transaction, real or unused, and
    // for every lock a claim or a vote re-made, in order. The lock nullifiers spent.
    this.lockTree = new NoteTree();
    this.lockSpent = new Set();
    // How many real locks the chain holds, per unit (public: whitepaper section 11).
    this.liveByUnit = RESERVE_LOCK_UNITS.map(() => 0n);
    this.proofBytes = proofBytes;
    this.book = need48(book, 'book');
    if (!this.book.equals(QR_REGTEST_BOOK) && [verifySpend, verifyLock, verifyBatch, verifyClaim, verifyReserve, proofBytes].some((f) => f && f[CLEAR_WITNESS])) {
      throw new Error('qr_ledger_clear_witness');
    }
    if (!this.book.equals(QR_REGTEST_BOOK) && [verifySpend, verifyLock, verifyBatch, verifyClaim, verifyReserve, proofBytes].some((f) => typeof f !== 'function' || f[REAL_VERIFIER] !== true)) {
      throw new Error('qr_ledger_real_verifier');
    }
    this.verifySpend = verifySpend;
    this.tree = new NoteTree();
    // The genesis allocation, when this network has one: one note, before any block.
    if (genesisNote !== null) this.tree.append(need48(genesisNote, 'genesis_note'));
    this.spent = new Set();
    // Blocks applied so far, and the tree sizes and roots after each block an anchor may name
    // (every block: a claim may name any of the last 73; the other trees only the 8-block steps).
    this.height = 0;
    this.steps = new Map([[0, this.step()]]);
  }

  // Everything a block can change in the ledger, as plain values (state_codec.js), and back.
  // dump() gives the live values, to be encoded at once; load() takes a decoded copy and puts
  // the ledger where the dump was taken. Both are of one book and one network's settings.
  dump() {
    return {
      height: this.height, tree: this.tree.done, claimTree: this.claimTree.done, lockTree: this.lockTree.done,
      spent: this.spent, claimed: this.claimed, shareSeen: this.shareSeen, lockSpent: this.lockSpent,
      credited: this.credited, sizes: this.sizes, liveByUnit: this.liveByUnit, reserveMinted: this.reserveMinted,
      ballot: this.ballot, ballotNext: this.ballotNext, steps: this.steps, rates: this.#rates, starts: this.#starts, results: this.#results,
    };
  }

  load(d) {
    const sets = ['spent', 'claimed', 'shareSeen', 'lockSpent'];
    const trees = ['tree', 'claimTree', 'lockTree'];
    const ok = d !== null && typeof d === 'object' && Number.isSafeInteger(d.height) && d.height >= 0
      && sets.every((k) => d[k] instanceof Set) && trees.every((k) => Array.isArray(d[k]) && Array.isArray(d[k][0]))
      && d.steps instanceof Map && d.ballot?.tags instanceof Map && (d.ballotNext === null || d.ballotNext?.tags instanceof Map) && typeof d.credited === 'bigint' && typeof d.reserveMinted === 'bigint'
      && [d.sizes, d.liveByUnit, d.rates, d.starts, d.results].every(Array.isArray) && d.liveByUnit.length === RESERVE_LOCK_UNITS.length && d.rates.length >= 1;
    if (!ok) throw new Error('qr_ledger_load');
    for (const k of trees) this[k].done = d[k];
    for (const k of sets) this[k] = d[k];
    this.height = d.height;
    this.credited = d.credited;
    this.sizes = d.sizes;
    this.liveByUnit = d.liveByUnit;
    this.reserveMinted = d.reserveMinted;
    this.ballot = d.ballot;
    this.ballotNext = d.ballotNext;
    this.steps = d.steps;
    this.#rates = d.rates;
    this.#starts = d.starts;
    this.#results = d.results;
  }

  // How many real locks the chain holds: one lock is one lock, whatever its unit.
  get liveLocks() {
    return this.liveByUnit.reduce((n, k) => n + k, 0n);
  }

  // How many votes the live locks have: one for a lock of pi SHE, two for a lock of 5.17 SHE
  // (params.js RESERVE_LOCK_VOTES). The most tags a ballot can hold.
  get liveVotes() {
    return this.liveByUnit.reduce((sum, n, unit) => sum + n * RESERVE_LOCK_VOTES[unit], 0n);
  }

  // The SHE held in live locks, in rho (the supply audit's "SHE put into locks").
  lockedRho() {
    return this.liveByUnit.reduce((sum, n, unit) => sum + n * RESERVE_LOCK_UNITS[unit], 0n);
  }

  // The roots and counts a block's header commits to, as they stand (block.js).
  state() {
    return {
      noteRoot: this.tree.rootAt(),
      claimRoot: this.claimTree.rootAt(),
      lockRoot: this.lockTree.rootAt(),
      nullifiers: BigInt(this.spent.size),
      claimNullifiers: BigInt(this.claimed.size),
      // The bytes the newest block counted (0 before any block).
      bytes: BigInt(this.sizes.length === 0 ? 0 : this.sizes[this.sizes.length - 1]),
    };
  }

  // The trees as an anchor step records them: the note tree and the claim tree.
  step() {
    return {
      size: this.tree.size,
      root: this.tree.rootAt().toString('hex'),
      claimSize: this.claimTree.size,
      claimRoot: this.claimTree.rootAt().toString('hex'),
      lockSize: this.lockTree.size,
      lockRoot: this.lockTree.rootAt().toString('hex'),
    };
  }

  // Is `anchor` a lock-tree root the next block may use? The same heights as a spend's anchor.
  lockAnchorKnown(anchor) {
    const hex = anchor.toString('hex');
    return anchorHeights(this.height + 1).some((h) => this.steps.get(h).lockRoot === hex);
  }

  // The Reserve rate of `epoch` in basis points; undefined until that epoch begins. Unknown is
  // not 0: nothing is paid at a rate that is not fixed.
  rateOf(epoch) {
    return this.#rates[epoch];
  }

  // The open ballot as it stands: each lock's last choice.
  ballotCount(ballot = this.ballot) {
    const count = { epoch: ballot.epoch, live: ballot.live, up: 0, hold: 0, down: 0 };
    for (const { choice } of ballot.tags.values()) count[choice] += 1;
    return count;
  }

  // The next epoch's ballot as the cutoff votes made it so far; null before the cutoff.
  nextBallotCount() {
    return this.ballotNext === null ? null : this.ballotCount(this.ballotNext);
  }

  // The epoch whose ballot a vote in the next block counts for: the running epoch's inside its
  // vote window, the next epoch's inside its cutoff (on every network the window ends where the
  // cutoff begins: reserve.js). null while an epoch waits for its first deposit: the rule names
  // no epoch to cast in then, and no vote is taken. A vote names this epoch + 1, the epoch its
  // ballot's result takes effect in.
  voteEpoch() {
    const { epoch, start, waiting } = this.reserveEpoch();
    if (waiting) return null;
    return this.height - start >= this.reserve.voteBlocks ? epoch + 1 : epoch;
  }

  // Does the block after next judge a Reserve transaction of this mode by other rules than the
  // next block? The epoch a vote or a withdrawal names, and the ballot a vote counts in, move
  // with the height: a vote's at the first block of a cutoff (from there it names the next
  // epoch), a vote's and a withdrawal's at the first block after an epoch ends (no vote is
  // taken while an epoch waits, and a withdrawal names the next epoch). A claim's never: a
  // period that has ended stays ended. Nor does anything move when a waiting epoch starts,
  // which a block's deposit decides: no vote is taken while it waits, and a withdrawal names
  // the epoch that starts.
  reserveMoves(mode) {
    const { start, waiting } = this.reserveEpoch();
    if (waiting || (mode !== 'vote' && mode !== 'withdraw')) return false;
    const after = this.height + 1 - start;
    return after === this.reserve.epochBlocks || (mode === 'vote' && after === this.reserve.voteBlocks);
  }

  // A transaction offered to the node that its tip did not name (QMempool.checkOffered: the
  // mempool, a stem or a relay from a peer): as the next block would take it, and then as the
  // block after next would. Such a transaction is held two blocks on at the soonest (R163), so
  // one whose Reserve rules move before then could never be held: it is not taken
  // (reserve_clock), so it is never shown, and its wallet builds it again after the next block.
  // One the tip named is held by the next block and judged by its rules alone.
  checkOffered(tx) {
    const checked = this.checkBlock([tx]);
    if (!checked.ok) return checked;
    if (checked.items[0].pubs.some((pub) => pub.reserve && this.reserveMoves(pub.mode))) return { ok: false, reason: 'reserve_clock' };
    return checked;
  }

  // The result of the ballot of a closed epoch; undefined while the epoch runs.
  ballotResult(epoch) {
    return this.#results[epoch];
  }

  // The Reserve epoch as the next block finds it. Running: { epoch, start, waiting: false },
  // the next block is block height + 1 - start of that epoch. Ended and not followed yet:
  // { epoch: the one that waits, start: null, waiting: true }; it starts with the first block
  // that holds a lock deposit. No number of blocks without one starts it.
  reserveEpoch() {
    const epoch = this.#starts.length - 1;
    const start = this.#starts[epoch];
    if (this.height < start + this.reserve.epochBlocks) return { epoch, start, waiting: false };
    return { epoch: epoch + 1, start: null, waiting: true };
  }

  // The last period of `epoch` that ended before the next block, as a claim names it; null
  // when none has (the epoch has not begun, or its first period still runs).
  lastEndedPeriod(epoch) {
    const start = this.#starts[epoch];
    if (start === undefined) return null;
    const ended = Math.min(RESERVE_PERIODS, Math.floor((this.height - start) / (this.reserve.epochBlocks / RESERVE_PERIODS)));
    return ended === 0 ? null : BigInt(epoch * RESERVE_PERIODS + ended - 1);
  }

  // The epoch the next block is in, or the one that waits for its first deposit.
  nextEpoch() {
    return this.reserveEpoch().epoch;
  }

  // Is `anchor` a note-tree root the next block may use? (The anchor rule.)
  anchorKnown(anchor) {
    const hex = anchor.toString('hex');
    return anchorHeights(this.height + 1).some((h) => this.steps.get(h).root === hex);
  }

  // Is `anchor` a claim-tree root the next block may use? (The claim rule.)
  claimAnchorKnown(anchor) {
    const hex = anchor.toString('hex');
    return freshHeights(this.height + 1).some((h) => this.steps.get(h).claimRoot === hex);
  }

  // Will the anchors of a checked transaction (`item`, its row of checkBlock) still be ones the
  // block after next may use? A list a block names is held by that block's child (R163), one
  // block further on than the mempool checks a transaction (C-1003, PROT F1): a list names only
  // what its child may still hold.
  anchorsHoldAhead(tx, item) {
    const stepped = anchorHeights(this.height + 2);
    // (The block after next may also name the root the next block leaves: no transaction
    // held now names that one.)
    const fresh = freshHeights(this.height + 2).filter((h) => h <= this.height);
    const at = (part, anchor) => {
      const hex = anchor.toString('hex');
      return (part === 'claimRoot' ? fresh : stepped).some((h) => this.steps.get(h)[part] === hex);
    };
    if (tx?.kind === QRESERVE_KIND) return at('root', tx.noteAnchor) && at('lockRoot', tx.lockAnchor);
    return item.pubs.every((pub) => at(pub.claim ? 'claimRoot' : 'root', pub.anchor));
  }

  // The freshest claim-tree anchor the next block may use: the claim tree as the last block
  // left it.
  freshAnchor() {
    return { height: this.height, claimSize: this.steps.get(this.height).claimSize };
  }

  // The newest anchor on the 8-block step the next block may use, as { height, size, claimSize,
  // lockSize }; null before height 8. A plain spend and a lock-tree anchor name this one.
  newestAnchor() {
    const [h] = anchorHeights(this.height + 1);
    if (h === undefined) return null;
    const { size, claimSize, lockSize } = this.steps.get(h);
    return { height: h, size, claimSize, lockSize };
  }

  // The levy bounds of a transaction's spends (`fees`, one for each): each at most the cap, and
  // together at least the floor once for each spend. A plain send or a lock is one spend; a batch
  // of n spends pays at least n rho in all, split any way, a spend of it at 0 included (Owner
  // ruling C-957). Returns a refusal reason or null.
  levyRefuse(fees) {
    if (fees.some((fee) => fee > LEVY_CAP_RHO)) return 'levy_cap';
    if (fees.reduce((sum, fee) => sum + fee, 0n) < LEVY_FLOOR_RHO * BigInt(fees.length)) return 'levy_floor';
    return null;
  }

  // The rules a spend or a lock transaction must keep before its proof is looked at, and keeps
  // while it waits: fresh nullifiers and an allowed anchor. Returns a refusal reason or null.
  rulesRefuse(pub, seen) {
    if (pub.nfs[0].equals(pub.nfs[1])) return 'nullifier_repeat';
    for (const nf of pub.nfs) {
      const k = nf.toString('hex');
      if (this.spent.has(k) || seen.has(k)) return 'double_spend';
    }
    if (!this.anchorKnown(pub.anchor)) return 'anchor_unknown';
    return null;
  }

  // The nullifiers a transaction shows, as the keys a block check holds them by, from its
  // public half alone: no proof is looked at. Throws on a malformed transaction.
  shows(tx) {
    const keys = (nfs) => nfs.map((nf) => nf.toString('hex'));
    if (tx?.kind === QBATCH_KIND) return batchPublicInputs(tx, this.book).spends.flatMap((spend) => keys(spend.nfs));
    if (tx?.kind === QCLAIM_KIND) return keys(claimPublicInputs(tx, this.book).nfs);
    if (tx?.kind === QRESERVE_KIND) {
      encodeReserveCore(tx);
      return keys([tx.noteNf, tx.lockNf]);
    }
    return keys((tx?.kind === QLOCK_KIND ? lockPublicInputs(tx, this.book) : publicInputs(tx, this.book)).nfs);
  }

  // A transaction this ledger passed before (`item`: its row of a checkBlock result), against
  // the ledger as it stands now: are its nullifiers still fresh and its anchors still allowed?
  // Returns a refusal reason or null. Its proof is not looked at again: it covers the public
  // inputs, and those do not change with the chain. A Reserve transaction is never asked about
  // here: whether the Reserve rules still take it (the epoch it must name, the ballot it counts
  // in, the ballot counts) moves with the height, so it goes through the whole check again
  // (checkBlock).
  stillTakes(item) {
    const seen = new Set();
    for (const pub of item.pubs) {
      if (pub.reserve) throw new Error('qr_ledger_recheck');
      const keys = pub.nfs.map((nf) => nf.toString('hex'));
      if (pub.claim) {
        if (keys.some((k) => this.claimed.has(k) || seen.has(k))) return 'double_claim';
        if (!this.claimAnchorKnown(pub.anchor)) return 'anchor_unknown';
      } else {
        const refusal = this.rulesRefuse(pub, seen);
        if (refusal) return refusal;
      }
      keys.forEach((k) => seen.add(k));
    }
    return null;
  }

  // Every check a transaction must pass. `seen` holds nullifiers of earlier transactions of the same block.
  // Returns { ok, pubs }: one public half for a spend or a lock transaction, one per spend for a batch.
  // proofs: false is for a transaction of a body that has dropped its proofs (checkBlock): every
  // rule is kept but the proof itself, which is not there to check. HELD is for one a mempool
  // holds (checkBlock `held`): every rule is kept, and the proof, which is there, is not read
  // again.
  check(tx, seen = new Set(), proofs = true) {
    const fail = (reason) => ({ ok: false, reason });
    if (proofs === false && tx?.proof !== undefined) return fail('malformed:pruned_proof');
    if (tx?.kind === QBATCH_KIND) return this.checkBatch(tx, seen, proofs);
    if (tx?.kind === QCLAIM_KIND) return this.checkClaim(tx, seen, proofs);
    if (tx?.kind === QRESERVE_KIND) return this.checkReserve(tx, seen, proofs);
    const lock = tx?.kind === QLOCK_KIND;
    const what = lock ? 'lock_proof' : 'spend_proof';
    let pub;
    try {
      if (!lock) encodeCore(tx);
      pub = lock ? lockPublicInputs(tx, this.book) : publicInputs(tx, this.book);
    } catch (e) {
      return fail(`malformed:${e.message}`);
    }
    if (lock && !this.verifyLock) return fail('lock_proof:no_verifier');
    const refusal = this.levyRefuse([pub.fee]) ?? this.rulesRefuse(pub, seen);
    if (refusal) return fail(refusal);
    const v = proofs !== true ? PRUNED : lock ? this.verifyLock(pub, tx.proof) : this.verifySpend(pub, tx.proof);
    if (!v || v.ok !== true) return fail(`${what}:${v && v.reason ? v.reason : 'refused'}`);
    return { ok: true, pubs: [pub] };
  }

  // The proof check of a transaction that its own bytes fix: { kind, pub, proof }, the verifier
  // (`kind`: 'spend', 'lock', 'batch', 'claim' or 'reserve') and what `check` hands it, made by the same
  // functions. For a check of proofs ahead of the blocks that hold them (QNode.proofsAhead): no
  // rule is checked here and no verifier is run. The public inputs of a Reserve transaction
  // carry what the chain mints for it: they are made here with what the chain would mint for it
  // as the ledger stands now (reserveMint, which changes nothing). Where the chain mints
  // something else when its block is taken, the check then has other public inputs, the
  // verdict made ahead is not its own, and the verifier runs as ever. null for a transaction
  // that cannot be read, and for a Reserve action for which the chain names no mint as the
  // ledger stands (reserveMint: for example a period or an epoch that has not come yet).
  proofCheck(tx) {
    try {
      if (tx?.kind === QBATCH_KIND) return { kind: 'batch', pub: batchPublicInputs(tx, this.book), proof: tx.proof };
      if (tx?.kind === QCLAIM_KIND) return { kind: 'claim', pub: claimPublicInputs(tx, this.book), proof: tx.proof };
      if (tx?.kind === QRESERVE_KIND) {
        encodeReserveCore(tx);
        const minted = this.reserveMint(tx, new Set());
        if (minted.reason || typeof minted.mint !== 'bigint') return null;
        return { kind: 'reserve', pub: reservePublicInputs(tx, this.book, minted.mint), proof: tx.proof };
      }
      if (tx?.kind === QLOCK_KIND) return { kind: 'lock', pub: lockPublicInputs(tx, this.book), proof: tx.proof };
      encodeCore(tx);
      return { kind: 'spend', pub: publicInputs(tx, this.book), proof: tx.proof };
    } catch {
      return null;
    }
  }

  // A batch: the levy floor over the batch (levyRefuse), every spend keeps the other rules of a
  // single spend, no nullifier repeats inside the batch, and one proof covers them all.
  checkBatch(batch, seen, proofs = true) {
    const fail = (reason) => ({ ok: false, reason });
    let pub;
    try {
      pub = batchPublicInputs(batch, this.book);
    } catch (e) {
      return fail(`malformed:${e.message}`);
    }
    if (!this.verifyBatch) return fail('batch_proof:no_verifier');
    const levy = this.levyRefuse(pub.spends.map((spend) => spend.fee));
    if (levy) return fail(levy);
    const mine = new Set(seen);
    for (const spend of pub.spends) {
      const refusal = this.rulesRefuse(spend, mine);
      if (refusal) return fail(refusal);
      for (const nf of spend.nfs) mine.add(nf.toString('hex'));
    }
    const v = proofs !== true ? PRUNED : this.verifyBatch(pub, batch.proof);
    if (!v || v.ok !== true) return fail(`batch_proof:${v && v.reason ? v.reason : 'refused'}`);
    return { ok: true, pubs: pub.spends, batch: true };
  }

  // A DINS claim: the levy bounds, 8 fresh claim nullifiers, an allowed anchor of the claim tree,
  // and its proof. Claim nullifiers have their own hash domain and their own spent set.
  checkClaim(tx, seen, proofs = true) {
    const fail = (reason) => ({ ok: false, reason });
    let pub;
    try {
      pub = claimPublicInputs(tx, this.book);
    } catch (e) {
      return fail(`malformed:${e.message}`);
    }
    if (!this.verifyClaim) return fail('claim_proof:no_verifier');
    if (pub.fee < LEVY_FLOOR_RHO) return fail('levy_floor');
    if (pub.fee > LEVY_CAP_RHO) return fail('levy_cap');
    const keys = pub.nfs.map((nf) => nf.toString('hex'));
    if (new Set(keys).size !== keys.length) return fail('claim_nullifier_repeat');
    if (keys.some((k) => this.claimed.has(k) || seen.has(k))) return fail('double_claim');
    if (!this.claimAnchorKnown(pub.anchor)) return fail('anchor_unknown');
    const v = proofs !== true ? PRUNED : this.verifyClaim(pub, tx.proof);
    if (!v || v.ok !== true) return fail(`claim_proof:${v && v.reason ? v.reason : 'refused'}`);
    return { ok: true, pubs: [pub] };
  }

  // A private Reserve transaction (reserve_tx.js): the levy bounds, a fresh lock nullifier and a
  // fresh note nullifier, allowed anchors of the lock tree and the note tree, the rule of its
  // action, and its proof. The chain, not the transaction, says what the action mints.
  checkReserve(tx, seen, proofs = true) {
    const fail = (reason) => ({ ok: false, reason });
    try {
      encodeReserveCore(tx);
    } catch (e) {
      return fail(`malformed:${e.message}`);
    }
    if (!this.verifyReserve) return fail('reserve_proof:no_verifier');
    if (typeof tx.fee !== 'bigint' || tx.fee < LEVY_FLOOR_RHO) return fail('levy_floor');
    if (tx.fee > LEVY_CAP_RHO) return fail('levy_cap');
    const lockKey = tx.lockNf.toString('hex');
    if (this.lockSpent.has(lockKey) || seen.has(lockKey)) return fail('lock_spent');
    const noteKey = tx.noteNf.toString('hex');
    if (this.spent.has(noteKey) || seen.has(noteKey)) return fail('double_spend');
    if (!this.anchorKnown(tx.noteAnchor)) return fail('anchor_unknown');
    if (!this.lockAnchorKnown(tx.lockAnchor)) return fail('lock_anchor_unknown');
    const minted = this.reserveMint(tx, seen);
    if (minted.reason) return fail(minted.reason);
    let pub;
    try {
      pub = reservePublicInputs(tx, this.book, minted.mint);
    } catch (e) {
      return fail(`malformed:${e.message}`);
    }
    // Its public inputs carry what the chain mints for it (reserveMint), which the transaction
    // fixes: nothing for a vote, the lock's unit for a withdrawal, a period's return at the rate
    // set once for the epoch a claim names; never the block's other transactions (`seen` only
    // refuses). A held one (HELD) was read on its way in, and its rules are checked in full again
    // after each block or reorg (QMempool afterBlock, afterReorg).
    const v = proofs !== true ? PRUNED : this.verifyReserve(pub, tx.proof);
    if (!v || v.ok !== true) return fail(`reserve_proof:${v && v.reason ? v.reason : 'refused'}`);
    for (const mark of minted.marks ?? []) seen.add(mark);
    return { ok: true, pubs: [pub] };
  }

  // The rule of a Reserve action that needs no secret, and what the chain mints for it:
  // { mint } or { reason }. `seen` holds what earlier transactions of the same block did.
  reserveMint(tx, seen) {
    if (tx.mode === 'vote') {
      // A vote names the epoch its ballot's result takes effect in: the epoch it counts for
      // (voteEpoch: its own inside the window, the next inside the cutoff) + 1. So a lock votes
      // from the block its leaf sits under an allowed lock anchor, in the epoch it was made in
      // too: its proof shows its unlock epoch (the one after it was made) is not after the
      // number named. It mints nothing. No vote is taken while an epoch waits for its first
      // deposit, the block that holds that deposit included: the rule names no epoch then.
      const { epoch, waiting } = this.reserveEpoch();
      const counts = this.voteEpoch();
      if (tx.num !== BigInt((counts ?? epoch) + 1)) return { reason: 'reserve_epoch' };
      if (waiting) return { reason: 'reserve_waiting' };
      // The ballot it counts in: the open one, or inside the cutoff the next (as the first
      // block of the cutoff makes it: the locks live before that block).
      const ballot = counts === epoch ? this.ballot : this.ballotNext ?? { live: this.liveVotes, tags: new Map() };
      // Eight ballots a tag in a ballot, one a block, and never more tags than the ballot has
      // votes (a lock of pi SHE one, a lock of 5.17 SHE two). The proof already gives each
      // lock no more tags than its votes; the chain counts all the same.
      const k = tx.tag.toString('hex');
      if (seen.has(`ballot:${k}`)) return { reason: 'ballot_repeat' };
      const cast = ballot.tags.get(k);
      if (cast && cast.count >= BALLOTS_PER_LOCK) return { reason: 'ballot_limit' };
      if (cast) return { mint: 0n, marks: [`ballot:${k}`] };
      const fresh = [...seen].filter((mark) => mark.startsWith('ballot-new:')).length;
      if (BigInt(ballot.tags.size + fresh) >= ballot.live) return { reason: 'ballot_over_locks' };
      return { mint: 0n, marks: [`ballot:${k}`, `ballot-new:${k}`] };
    }
    if (tx.mode === 'withdraw') {
      // A withdrawal names the epoch of its block, or the one that waits, and returns the
      // lock's unit: a lock is unlocked from the end of the epoch it was made in.
      if (tx.num !== BigInt(this.nextEpoch())) return { reason: 'reserve_epoch' };
      return { mint: lockUnitRho(tx.unit) };
    }
    // A claim names a period (16 an epoch) that ended before its block, and mints one
    // period's locked return at the rate fixed for that period's epoch. The period named is
    // not the lock's own: the proof shows the lock's period is in the same epoch and not
    // after the one named, so the amount is right and the lock's period stays hidden. A period of an epoch
    // that has not begun has not ended: nothing accrues while an epoch waits.
    const periods = BigInt(RESERVE_PERIODS);
    const epoch = Number(tx.num / periods);
    const start = this.#starts[epoch];
    if (start === undefined) return { reason: 'claim_early' };
    const ends = BigInt(start) + (tx.num % periods + 1n) * BigInt(this.reserve.epochBlocks / RESERVE_PERIODS);
    if (ends > BigInt(this.height)) return { reason: 'claim_early' };
    const bps = this.#rates[epoch];
    if (bps === undefined) return { reason: 'reserve_rate_unknown' };
    return { mint: periodReturnRho(lockUnitRho(tx.unit), bps) };
  }

  // Apply one block: its credit first, then each transaction's notes, in order. All or nothing.
  // credits: the block's total as DINS credit, a list of { commitment, amount }: one per share
  // credited (and one per pool fee, under the pool's fee-key commitment). Every node recomputes
  // the list; a share commitment is credited once. No note is created by a block reward.
  // A spend or a claim anchors to a root 9 to 73 blocks back, never to this block's own leaves.
  applyBlock(txs, credits = []) {
    const refused = this.creditsRefuse(credits);
    if (refused) return { ok: false, reason: refused, index: -1 };
    const checked = this.checkBlock(txs);
    return checked.ok ? this.commitBlock(checked, credits) : checked;
  }

  // The reason a credit list is refused, or null.
  creditsRefuse(credits) {
    const fresh = new Set();
    for (const c of credits) {
      // A credit is a share commitment and an amount: no miner name, address or other field.
      const ok = c && Buffer.isBuffer(c.commitment) && c.commitment.length === DIGEST_LEN && typeof c.amount === 'bigint' && c.amount >= 1n && c.amount <= U64_MAX
        && Object.keys(c).length === 2;
      if (!ok) return 'malformed:credit';
      const k = c.commitment.toString('hex');
      if (this.shareSeen.has(k) || fresh.has(k)) return 'credit_repeat';
      fresh.add(k);
    }
    return null;
  }

  // The most bytes the next block may carry: twice the median of the last 100 block sizes,
  // and never over the 48 MiB ceiling.
  blockBytesLimit() {
    return Math.min(MAX_FRESH_BLOCK_BYTES, SIZE_GROWTH * sizeMedian(this.sizes));
  }

  // Check a block's transactions against the ledger as it stands, changing nothing:
  // { ok: true, bytes, items } or { ok: false, reason, index }.
  // counted: for the transactions of a body that has dropped its proofs (block.js prunedTxs),
  // the bytes the block counted when it was whole. Every rule is kept but the proofs, which are
  // not there: the caller answers for taking such a body at all (a node takes one only 1,000
  // blocks under checked work). The count cannot be less than the bytes still there.
  // listed: the bytes of the list the block names for the next one (block.js NEXT_DIGEST_BYTES
  // for each digest; R163, C-1003 PROT F2), counted with its transactions.
  // held: the transactions are ones a mempool holds (QMempool), whole, each passed by this
  // ledger, its proof included, at the state it stands at now: every rule is checked again
  // (bytes, nullifiers, anchors, levy, the Reserve counts) and no proof is read again. Any kind
  // but a Reserve transaction has a proof bound to public inputs worked out from the
  // transaction and the book alone (publicInputs, batchPublicInputs, claimPublicInputs,
  // lockPublicInputs), read when it was taken. A Reserve transaction's public inputs carry what
  // the chain mints for it (reserveMint), which the transaction fixes (nothing for a vote, the
  // lock's unit for a withdrawal, a period's return at the rate set once for the epoch a claim
  // names), never what else is in the block; the mempool reads its proof when it is taken, and
  // checks its rules in full again after each block or reorg (afterBlock, afterReorg). Never
  // for a block from a peer: its proofs were never checked.
  checkBlock(txs, counted = null, listed = 0, held = false) {
    if (!Number.isSafeInteger(listed) || listed < 0) throw new Error('qr_ledger_listed');
    if (typeof held !== 'boolean' || (held && counted !== null)) throw new Error('qr_ledger_held');
    // Every item's kind, by name, before a byte is counted or a proof read (R43).
    const unknown = txs.findIndex((tx) => !kindKnown(tx));
    if (unknown >= 0) return { ok: false, reason: 'tx_kind', index: unknown };
    const proofs = counted === null;
    const own = proofs ? blockBytes(txs, this.proofBytes) : null;
    const bytes = proofs ? (own === null ? null : own + listed) : counted;
    if (!proofs) {
      if (!Number.isSafeInteger(counted) || counted < 0) return { ok: false, reason: 'malformed:bytes', index: -1 };
      const shown = blockBytes(txs, () => 0);
      if (shown === null) return { ok: false, reason: 'malformed:bytes', index: -1 };
      if (counted < shown + listed) return { ok: false, reason: 'block_bytes_claim', index: -1 };
    }
    if (bytes === null) return { ok: false, reason: 'malformed:bytes', index: -1 };
    if (!freshBlockBytesOk(bytes)) return { ok: false, reason: 'block_bytes', index: -1 };
    // No block over twice the median of the last 100, however it reaches the ledger.
    if (bytes > this.blockBytesLimit()) return { ok: false, reason: 'block_size_limit', index: -1 };
    const seen = new Set();
    const pubs = [];
    // Withdrawals of this block, by unit: a block never takes more locks off the count than
    // the chain holds, so commitBlock has nothing left to refuse.
    const withdrawn = RESERVE_LOCK_UNITS.map(() => 0n);
    for (let i = 0; i < txs.length; i++) {
      const r = this.check(txs[i], seen, held ? HELD : proofs);
      if (!r.ok) return { ok: false, reason: r.reason, index: i };
      for (const pub of r.pubs) {
        for (const nf of pub.nfs) seen.add(nf.toString('hex'));
        if (pub.reserve && pub.mode === 'withdraw') {
          withdrawn[pub.unit] += 1n;
          if (withdrawn[pub.unit] > this.liveByUnit[pub.unit]) return { ok: false, reason: 'reserve_live_locks', index: i };
        }
      }
      pubs.push(r);
    }
    return { ok: true, bytes, items: pubs };
  }

  // What the Reserve clock makes of the next block, changing nothing. A block that holds a
  // lock deposit while an epoch waits starts that epoch: it is the epoch's block 1. `terms`
  // are the terms of a lock made in the block; none while the epoch waits (such a block holds
  // no deposit).
  #opening(pubs) {
    const before = this.reserveEpoch();
    const opens = before.waiting && pubs.some((item) => item.pubs.some((pub) => pub.lockCms));
    const start = opens ? this.height : before.start;
    const terms = start === null ? null : lockTerms(before.epoch, this.height + 1 - start, this.reserve);
    return { before, opens, start, terms };
  }

  // The roots and counts the ledger will have after a block that checkBlock and creditsRefuse
  // passed on this same state, and the bytes that block counted: what the block's header
  // commits to (block.js). Changes nothing.
  stateAfter({ bytes, items: pubs }, credits = []) {
    const { terms } = this.#opening(pubs);
    const notes = [];
    const locks = [];
    let spent = 0;
    let claimed = 0;
    for (const item of pubs) {
      for (const pub of item.pubs) {
        if (pub.claim) {
          claimed += pub.nfs.length;
          notes.push(pub.cm);
        } else if (pub.reserve) {
          spent += 1;
          if (pub.mode !== 'withdraw') locks.push(pub.newLeaf);
          notes.push(pub.cm);
        } else if (pub.lockCms) {
          spent += pub.nfs.length;
          locks.push(...pub.lockCms.map((cm) => firstLockLeaf(cm, terms)));
          notes.push(pub.changeCm);
        } else {
          spent += pub.nfs.length;
          notes.push(...pub.cms);
        }
      }
    }
    return {
      noteRoot: this.tree.rootWith(notes),
      claimRoot: this.claimTree.rootWith(credits.map((c) => claimLeaf(c.commitment, c.amount))),
      lockRoot: this.lockTree.rootWith(locks),
      nullifiers: BigInt(this.spent.size + spent),
      claimNullifiers: BigInt(this.claimed.size + claimed),
      bytes: BigInt(bytes),
    };
  }

  // Apply a block that checkBlock and creditsRefuse passed on this same ledger state.
  commitBlock({ bytes, items: pubs }, credits) {
    const { before, opens, start, terms } = this.#opening(pubs);
    // The last block of an epoch fixes the rate of the next. Worked out before anything is
    // changed, so a rule that gives no rate leaves the ledger as it was.
    const begins = start !== null && this.height + 1 === start + this.reserve.epochBlocks ? before.epoch + 1 : null;
    const rate = begins === null ? null : reserveRateOk(this.#rateRule(begins, this.#rates[begins - 1], this.reserve));
    if (opens) this.#starts.push(start);
    // The first block of the cutoff opens the next epoch's ballot on the locks live before it;
    // every lock made from then on is added as it is made (below). It becomes the open ballot
    // when the epoch ends and keeps that count when the next epoch starts, so a lock withdrawn
    // after a ballot it cast still counts there, beside that ballot.
    const cutoff = !before.waiting && this.height - before.start >= this.reserve.voteBlocks;
    if (cutoff && this.ballotNext === null) this.ballotNext = { epoch: before.epoch + 1, live: this.liveVotes, tags: new Map() };
    const credited = credits.map((c) => {
      this.shareSeen.add(c.commitment.toString('hex'));
      this.credited += c.amount;
      return this.claimTree.append(claimLeaf(c.commitment, c.amount));
    });
    // credits[i]: where credit i sits in the claim tree.
    // positions[i]: where block item i's money notes sit in the note tree: two for a spend, one
    // for a claim or a Reserve transaction, one (the change) for a lock transaction, and for a
    // batch one pair per spend.
    // lockPositions[i]: where a lock transaction's 16 slots sit in the lock tree, or where the
    // one leaf a claim or a vote put back sits, else null.
    const positions = [];
    const lockPositions = [];
    for (const item of pubs) {
      const placed = item.pubs.map((pub) => {
        if (pub.claim) {
          for (const nf of pub.nfs) this.claimed.add(nf.toString('hex'));
          return [this.tree.append(pub.cm)];
        }
        if (pub.reserve) {
          this.spent.add(pub.noteNf.toString('hex'));
          this.lockSpent.add(pub.lockNf.toString('hex'));
          if (pub.mode === 'withdraw') {
            if (this.liveByUnit[pub.unit] < 1n) throw new Error('qr_ledger_live_locks');
            this.liveByUnit[pub.unit] -= 1n;
          } else {
            // The lock goes back into the lock tree as its new leaf.
            lockPositions[positions.length] = [this.lockTree.append(pub.newLeaf)];
            this.reserveMinted += pub.mint;
          }
          if (pub.mode === 'vote') {
            // Inside the cutoff a vote counts for the next epoch's ballot.
            const ballot = cutoff ? this.ballotNext : this.ballot;
            const k = pub.tag.toString('hex');
            ballot.tags.set(k, { count: (ballot.tags.get(k)?.count ?? 0) + 1, choice: QRESERVE_CHOICES[pub.choice] });
          }
          return [this.tree.append(pub.cm)];
        }
        for (const nf of pub.nfs) this.spent.add(nf.toString('hex'));
        if (!pub.lockCms) return pub.cms.map((cm) => this.tree.append(cm));
        // Each slot's first leaf carries the terms of the block it is mined in.
        lockPositions[positions.length] = pub.lockCms.map((cm) => this.lockTree.append(firstLockLeaf(cm, terms)));
        this.liveByUnit[pub.unit] += BigInt(pub.locks);
        // Every lock made may vote, from the epoch it is made in: each ballot open counts its
        // votes (a lock transaction shows its unit).
        const votes = BigInt(pub.locks) * RESERVE_LOCK_VOTES[pub.unit];
        this.ballot.live += votes;
        if (this.ballotNext !== null) this.ballotNext.live += votes;
        return [this.tree.append(pub.changeCm)];
      });
      lockPositions[positions.length] ??= null;
      positions.push(item.batch ? placed : placed[0]);
    }
    this.height += 1;
    if (begins !== null) {
      this.#rates[begins] = rate;
      // The ballot of the epoch that ends is tallied. The next epoch's ballot, with the votes
      // its cutoff cast, is the open one from now; no vote is taken until that epoch starts.
      // (A network with no cutoff has no next ballot yet: it opens here on the locks live.)
      const { live, up, hold, down } = this.ballotCount();
      this.#results[begins - 1] = tallyBallot({ live, up, hold, down });
      this.ballot = this.ballotNext ?? { epoch: begins, live: this.liveVotes, tags: new Map() };
      this.ballotNext = null;
    }
    // The sizes the block size median is taken over (payout.js): the last 100 blocks.
    this.sizes.push(bytes);
    if (this.sizes.length > 100) this.sizes.shift();
    this.steps.set(this.height, this.step());
    for (const h of this.steps.keys()) if (this.height + 1 - h > ANCHOR_MAX_DEPTH + ANCHOR_STEP) this.steps.delete(h);
    // lockTerms: the terms this block gave the locks made in it (null while an epoch waits).
    return { ok: true, credits: credited, positions, lockPositions, lockTerms: terms, root: this.tree.rootAt() };
  }
}
