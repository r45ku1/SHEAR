// Quantum-resistant coin rules: the block total and its size penalty terms (whitepaper sections
// 2, 5 and 6). Each block pays its whole total
//   pot + hash bonus + levy - its own size penalty + its share of earlier penalties released
// across the credited work at one rate per unit of work. Nothing in the total goes to the
// finder alone: the finder's share is one share in the window, paid at the same rate as every
// other, so a participant's share earns pot and levy as well as the hash bonus, which never
// falls below 1 rho (owner ruling C-792). A block states no amounts: every node
// works the credit out from the window.
//
// The window (which shares, in which order, with what weight) comes from the share DAG
// (share_dag.js): a QPayout that holds a DAG takes the block's header, coinbase and shares and
// works the pay statement out itself. Without a DAG it takes a pay statement as given, which is
// for tests of the split alone; a node always gives it the DAG.
import { DIGEST_LEN, U64_MAX } from './suite.js';
import { RHO_PER_SHE, SIZE_MEDIAN_BLOCKS, SIZE_FLOOR_BYTES, SIZE_GROWTH, sizeMedian } from './params.js';
import { stepHashBonus, HASH_BONUS_FLOOR_RHO } from './reserve.js';
import { blockBody, bodyTemplate, prunedTxs, itemDigest, nextBodyRoot, seatRoot, nextListFault, MAX_NEXT_ITEMS, NEXT_DIGEST_BYTES } from './block.js';
import { blockBytes } from './ledger.js';
import { POOL_FEE_RATES_BPS, coinbaseCommitments } from './share_dag.js';

// The pot: 1 SHE per block, less 0.01 SHE each epoch, to a floor of 0.20 SHE from epoch 80.
export const POT_START_RHO = RHO_PER_SHE;
export const POT_STEP_RHO = RHO_PER_SHE / 100n;
export const POT_FLOOR_RHO = RHO_PER_SHE / 5n;
export function potRho(epoch) {
  if (!Number.isSafeInteger(epoch) || epoch < 0) throw new Error('qr_epoch');
  const pot = POT_START_RHO - POT_STEP_RHO * BigInt(epoch);
  return pot > POT_FLOOR_RHO ? pot : POT_FLOOR_RHO;
}

// A pool's fee: per share, at most 2% of that share's credit, taken out of it.
export const POOL_FEE_MAX_BPS = 200;

// Block size. The whitepaper fixes the shape of the rule (a median of recent blocks, a working
// floor, a penalty above the median, a hard ceiling, a release over a fixed number of blocks)
// and leaves the numbers open. The ceiling is the 48 MiB of C-819. The owner ruled the rest on
// 12 Dec 2026 (C-829): the median of the last 100 blocks, a 6 MiB floor, growth to at most
// twice the median, a penalty of pot x (excess / median)^2, released over 100 blocks.
// The median, the floor and the growth limit are in params.js: the ledger keeps the limit of
// twice the median for every block (ledger.js checkBlock); the penalty is worked out here.
export { SIZE_MEDIAN_BLOCKS, SIZE_FLOOR_BYTES, SIZE_GROWTH, sizeMedian };
export const PENALTY_RELEASE_BLOCKS = 100;

// The size penalty in whole rho, rounded down: 0 up to the median, pot x (excess / median)^2
// above it, the whole pot at twice the median. Null over twice the median: no such block.
export function sizePenalty({ bytes, median, pot }) {
  if (bytes <= median) return 0n;
  if (bytes > SIZE_GROWTH * median) return null;
  const excess = BigInt(bytes - median);
  const m = BigInt(median);
  return (pot * excess * excess) / (m * m);
}

// How a penalty comes back: equal whole-rho parts over the next 100 blocks, any remainder in
// the last of them.
export function releaseParts(penalty) {
  const n = BigInt(PENALTY_RELEASE_BLOCKS);
  const parts = new Array(PENALTY_RELEASE_BLOCKS).fill(penalty / n);
  parts[PENALTY_RELEASE_BLOCKS - 1] += penalty % n;
  return parts;
}

// The total split across the window at one rate per unit of work, in window order. Share i is
// paid floor(total x work up to and with i / all work) less what the shares before it were paid,
// so the credits add up to exactly the total and every node finds the same figures.
export function creditByWork(total, window) {
  const all = window.reduce((sum, e) => sum + e.work, 0n);
  let done = 0n;
  let paid = 0n;
  return window.map((e) => {
    done += e.work;
    const upTo = (total * done) / all;
    const amount = upTo - paid;
    paid = upTo;
    return { commitment: e.commitment, amount };
  });
}

const isDigest = (b) => Buffer.isBuffer(b) && b.length === DIGEST_LEN;
const WEIGHT_LIMIT = 1n << 192n;
const TEMPLATE_PARTS = ['coreRoot', 'deliveryRoot', 'proofRoot', 'noteRoot', 'claimRoot', 'lockRoot', 'items', 'nullifiers', 'claimNullifiers', 'bytes'];
const isAmount = (v, min) => typeof v === 'bigint' && v >= min && v <= U64_MAX;
const hasOnly = (o, ...keys) => o !== null && typeof o === 'object' && !Array.isArray(o) && Object.keys(o).length === keys.length && keys.every((k) => Object.hasOwn(o, k));

export class QPayout {
  // ledger: the QLedger the blocks apply to. The pot steps once every epoch length of the
  // ledger's Reserve clock, counted in blocks from genesis: supply is a function of height
  // alone, whether or not a Reserve epoch is running (owner ruling C-838). hashBonusRho: the hash bonus per unit of share
  // work, in rho; 1 at launch, moved only by Reserve vote, and never below 1 (C-792).
  // dag: the ShareDag of the same chain; with it applyBlock takes a block, never a pay statement.
  // proofWire(proof) -> a proof's wire bytes, for the body root (block.js blockBody).
  // Where the last block applied was refused ('dag': by the share DAG; applyBlock). Not part
  // of the payout's state: a payout read back from a store is the payout that was written.
  #refusedAt = null;
  get refusedAt() {
    return this.#refusedAt;
  }

  constructor({ ledger, hashBonusRho = 1n, dag = null, proofWire = (p) => p, ...other } = {}) {
    if (!ledger || !ledger.reserve || Object.keys(other).length > 0 || !isAmount(hashBonusRho, HASH_BONUS_FLOOR_RHO)) throw new Error('qr_payout');
    if (dag !== null && (typeof dag.checkBlock !== 'function' || !Buffer.isBuffer(dag.book) || !dag.book.equals(ledger.book))) throw new Error('qr_payout_dag');
    if (typeof proofWire !== 'function') throw new Error('qr_payout');
    this.ledger = ledger;
    this.dag = dag;
    this.proofWire = proofWire;
    this.epochBlocks = ledger.reserve.epochBlocks;
    this.hashBonusRho = hashBonusRho;
    // The epoch hashBonusRho stands for: the one the ledger's next block is in.
    this.epoch = ledger.nextEpoch();
    // Credit paid to shares still inside some window, by share commitment.
    this.pending = new Map();
    // Share commitments whose credit has entered the claim tree.
    this.matured = new Set();
    // Penalty parts still to be released, by the height that pays them.
    this.release = new Map();
    // Every rho paid out as credit, for the supply audit.
    this.paid = 0n;
    // The list the chain's newest block named: the digests of the transactions the next block
    // may hold a part of, in the order named (R163; SY-12 A, SY-27 A). Genesis names none.
    this.next = [];
  }

  // Everything a block can change in the payout, as plain values (state_codec.js), and back.
  // dump() gives the live values, to be encoded at once; load() takes a decoded copy.
  dump() {
    const { hashBonusRho, epoch, pending, matured, release, paid, next } = this;
    return { hashBonusRho, epoch, pending, matured, release, paid, next };
  }

  load(d) {
    const ok = d !== null && typeof d === 'object' && isAmount(d.hashBonusRho, HASH_BONUS_FLOOR_RHO) && Number.isSafeInteger(d.epoch) && d.epoch >= 0
      && d.pending instanceof Map && d.matured instanceof Set && d.release instanceof Map && typeof d.paid === 'bigint'
      && Array.isArray(d.next) && d.next.length <= MAX_NEXT_ITEMS && d.next.every((x) => Buffer.isBuffer(x) && x.length === NEXT_DIGEST_BYTES);
    if (!ok) throw new Error('qr_payout_load');
    Object.assign(this, { hashBonusRho: d.hashBonusRho, epoch: d.epoch, pending: d.pending, matured: d.matured, release: d.release, paid: d.paid, next: d.next });
  }

  // The pot of the block at `height`: blocks 1 to epochBlocks pay the first step, and so on.
  potAt(height) {
    return potRho(Math.floor((height - 1) / this.epochBlocks));
  }

  // When a Reserve epoch has ended: its ballot, as the ledger tallied it from the votes in its
  // blocks, moves the hash bonus one step, from the first block after that epoch.
  roll() {
    const epoch = this.ledger.nextEpoch();
    for (; this.epoch < epoch; this.epoch++) {
      const result = this.ledger.ballotResult(this.epoch);
      if (result === undefined) throw new Error('qr_payout_ballot');
      this.hashBonusRho = stepHashBonus(this.hashBonusRho, result);
    }
  }

  accrued(commitment) {
    return this.pending.get(commitment.toString('hex')) ?? 0n;
  }

  // Apply one block. pay is the block's pay statement and nothing else:
  //   window:  the credited shares the block pays, oldest first, the finder's own share among
  //            them: { commitment, work }, and for a share mined through a pool also
  //            { feeBps, poolCommitment }.
  //   newWork: the work of the shares this block's DAG root commits for the first time.
  //   matured: commitments of shares that have left every window; each one's whole accrued
  //            credit enters the claim tree, once.
  // Returns the ledger's result with `total`, or { ok: false, reason, index }.
  //
  // With a share DAG the second argument is the block instead: { header, coinbase, template,
  // shares, seats, next } (share_dag.js checkBlock; `next` the list it names, block.js
  // nextListFault, whose digests count toward its bytes: C-1003, PROT F2). The DAG checks the shares and the block's own header
  // share and gives the pay statement. The block's template, which its header commits to, must
  // be exactly what these transactions and this ledger give: the three roots of the body, the
  // ledger's roots and counts after the block, final credit included, and the bytes the size
  // rules count for these transactions. The result also carries
  // the block's `id` and `dagRoot`, and `matured`: each credit that entered the claim tree, as
  // { commitment, amount, index }. A refused block changes nothing, in the DAG or the ledger.
  // pruned: { body } in place of `txs` (null then), for a block whose body has dropped its
  // proofs: the body as it is held. The block goes through every check but the proofs
  // themselves; its header commits to the proof root the body kept and to the bytes the block
  // counted when it was whole (owner ruling C-846), so its size is the template's, as the
  // header's work stands on it. The caller answers for taking such a body at all.
  applyBlock(txs, block, pruned = null) {
    if (!this.dag) {
      if (pruned !== null) throw new Error('qr_payout_dag');
      return this.#pay(txs, block);
    }
    // Where the last block was refused: 'dag' when the share DAG refused it (its header
    // parts, shares and seats), before its body was looked at; null otherwise.
    this.#refusedAt = null;
    if (pruned !== null) {
      if (txs !== null || !hasOnly(pruned, 'body')) throw new Error('qr_payout_pruned');
      txs = prunedTxs(pruned.body);
    }
    // A block names a list, if an empty one: one without is not a block (a pay statement, say).
    if (block === null || typeof block !== 'object' || !Object.hasOwn(block, 'next')) return { ok: false, reason: 'malformed:block', index: -1 };
    const listFault = nextListFault(block);
    if (listFault) return { ok: false, reason: listFault, index: -1 };
    const { next } = block;
    const listed = NEXT_DIGEST_BYTES * next.length;
    const checked = this.dag.checkBlock(block);
    if (!checked.ok) {
      this.#refusedAt = 'dag';
      return checked;
    }
    // The template is under the header now (the DAG checked that). A body without proofs is
    // sized by it; a whole one is sized by its own bytes and held to it below.
    let counted = null;
    if (pruned !== null) {
      if (block.template.bytes > BigInt(Number.MAX_SAFE_INTEGER)) return { ok: false, reason: 'malformed:bytes', index: -1 };
      counted = Number(block.template.bytes);
    }
    const matured = this.#withCredit(checked.pay.matured);
    let after;
    const bind = (ledgerChecked, credits) => {
      const want = this.#template(txs, ledgerChecked, credits, pruned?.body);
      if (want.reason) return want.reason;
      after = want.state;
      // First that the body is the one the header commits to; only then whether it is the one
      // the parent named.
      if (!TEMPLATE_PARTS.every((k) => (Buffer.isBuffer(want.template[k]) ? want.template[k].equals(block.template[k]) : want.template[k] === block.template[k]))) return 'block_template';
      return this.#heldFault(txs, ledgerChecked, pruned !== null);
    };
    const applied = this.#pay(txs, { ...checked.pay, matured }, bind, counted, listed);
    if (!applied.ok) return applied;
    let now;
    try {
      this.dag.commitBlock(checked);
      this.next = next.map((d) => Buffer.from(d));
      now = this.ledger.state();
    } catch (e) {
      throw new Error('qr_payout_state', { cause: e });
    }
    // The ledger now stands where the header said it would. Anything else is a fault in
    // these rules, and no block may be built on it (a node stops on it).
    if (Object.keys(now).some((k) => (Buffer.isBuffer(now[k]) ? !now[k].equals(after[k]) : now[k] !== after[k]))) throw new Error('qr_payout_state');
    return { ...applied, id: checked.id, dagRoot: checked.dagRoot };
  }

  // The canonical body (R163, Owner rulings SY-12 A, C-947, and SY-27 A, C-1003): a block holds
  // a part of the transactions its parent named, in the order named, and in the canonical
  // order, most levy per byte first and equal rates by digest (as QMempool.select builds it),
  // so the maker of the parent chose which transactions and nothing of their order. Any part
  // is valid, none included (owner ruling C-859, D8 choice B): a list no one can meet in full,
  // because a transaction in it was never served, no longer holds, is out of order or over the
  // room, costs the child only what cannot be held. The order needs each transaction's bytes,
  // proof included; a body without its proofs is held to its parent's list alone (its header's
  // work stands for the rest, as for the proofs).
  // null, or the reason the block is refused for.
  #heldFault(txs, ledgerChecked, pruned) {
    if (txs.length === 0) return null;
    let digests;
    try {
      digests = txs.map((tx) => itemDigest(tx, this.ledger.book));
    } catch (e) {
      return `malformed:${e.message}`;
    }
    if (!pruned) {
      const rate = ledgerChecked.items.map((item, i) => ({ fee: item.pubs.reduce((s, pub) => s + pub.fee, 0n), bytes: BigInt(blockBytes([txs[i]], this.ledger.proofBytes)) }));
      for (let i = 1; i < txs.length; i++) {
        const [a, b] = [rate[i - 1], rate[i]];
        const richer = b.fee * a.bytes > a.fee * b.bytes;
        const same = b.fee * a.bytes === a.fee * b.bytes;
        if (richer || (same && Buffer.compare(digests[i - 1], digests[i]) >= 0)) return 'body_order';
      }
    }
    // A part of the list in the order named: each digest later in the list than the one
    // before it (a list names none twice, nextListFault).
    let at = 0;
    for (const d of digests) {
      while (at < this.next.length && !this.next[at].equals(d)) at += 1;
      if (at === this.next.length) return 'next_body';
      at += 1;
    }
    return null;
  }

  // A share that was paid nothing has no credit to enter the claim tree.
  #withCredit(matured) {
    return matured.filter((c) => this.pending.has(c.toString('hex')));
  }

  // The template of a block of these transactions and these final credits on this ledger.
  #template(txs, ledgerChecked, credits, body = null) {
    try {
      const state = this.ledger.stateAfter(ledgerChecked, credits);
      return { state, template: bodyTemplate(body ?? blockBody(txs, this.proofWire), state) };
    } catch (e) {
      return { reason: `malformed:${e.message}` };
    }
  }

  // What a miner builds on: the template of a block on the tip at `timeMs` with these
  // transactions and these shares (share_dag.js checkShares), naming the transactions of the
  // block after it by `next` (their digests; the template carries their nextBodyRoot, and they
  // count toward the block's bytes) and the shares it must commit by `seats`
  // (checkSeats; the template carries their seatRoot), and the target it must meet. coinbase:
  // the coinbase the block will carry, when its maker gives it: a share the block commits or
  // seats that claims one of its commitments would make the block invalid, so the template is
  // refused for it (`seat_conflict`, at the share's place; C-1005, SY-28 A item 5).
  // { ok: true, bits, template } or { ok: false, reason, index }. Changes nothing.
  candidate(txs, shares, timeMs, next = [], seats = [], coinbase = null) {
    const fail = (reason) => ({ ok: false, reason, index: -1 });
    if (!this.dag) throw new Error('qr_payout_dag');
    if (!Array.isArray(next)) throw new Error('qr_payout_next');
    const nextRoot = nextBodyRoot(next);
    if (coinbase !== null) {
      const own = new Set(coinbaseCommitments(coinbase));
      // A share whose coinbase is malformed claims nothing here: the DAG's check below names it.
      const claims = (w) => {
        try {
          return coinbaseCommitments(w.coinbase);
        } catch {
          return [];
        }
      };
      for (const list of [shares, seats]) {
        const at = list.findIndex((w) => claims(w).some((c) => own.has(c)));
        if (at >= 0) return { ok: false, reason: 'seat_conflict', index: at };
      }
    }
    const bits = this.dag.bitsRule(this.dag.tip, timeMs);
    if (bits === null) return fail('share_time');
    const fresh = new Set();
    const seen = this.dag.checkShares(shares, bits, fresh);
    if (!seen.ok) return seen;
    const seated = this.dag.checkSeats(seats, fresh);
    if (!seated.ok) return seated;
    const ledgerChecked = this.ledger.checkBlock(txs, null, NEXT_DIGEST_BYTES * next.length);
    if (!ledgerChecked.ok) return ledgerChecked;
    const credits = this.#credits(this.#withCredit(seen.matured));
    const refused = this.ledger.creditsRefuse(credits);
    if (refused) return fail(refused);
    const made = this.#template(txs, ledgerChecked, credits);
    if (made.reason) return fail(made.reason);
    return { ok: true, bits, template: { ...made.template, dagRoot: seen.dagRoot, nextRoot, seatRoot: seatRoot(seated.seats.map((s) => s.id)) } };
  }

  #credits(matured) {
    return matured.map((c) => ({ commitment: c, amount: this.pending.get(c.toString('hex')) }));
  }

  #pay(txs, pay, bind = null, counted = null, listed = 0) {
    const fail = (reason) => ({ ok: false, reason, index: -1 });
    if (!hasOnly(pay, 'window', 'newWork', 'matured') || !Array.isArray(pay.window) || !Array.isArray(pay.matured) || !isAmount(pay.newWork, 0n)) return fail('malformed:pay');
    if (pay.window.length === 0) return fail('pay_window');
    const inWindow = new Set();
    for (const e of pay.window) {
      const fee = hasOnly(e, 'commitment', 'work', 'feeBps', 'poolCommitment');
      if (!fee && !hasOnly(e, 'commitment', 'work')) return fail('malformed:pay_share');
      // `work` is the share's weight in this block's windows; it is not held to 64 bits.
      if (!isDigest(e.commitment) || typeof e.work !== 'bigint' || e.work < 1n || e.work >= WEIGHT_LIMIT) return fail('malformed:pay_share');
      if (fee && (!isDigest(e.poolCommitment) || !Number.isSafeInteger(e.feeBps) || e.feeBps < 1)) return fail('malformed:pay_share');
      // The rate is one of the public list. The share DAG holds every share to it already;
      // the payout holds to it by itself too.
      if (fee && (e.feeBps > POOL_FEE_MAX_BPS || !POOL_FEE_RATES_BPS.includes(e.feeBps))) return fail('pay_fee_rate');
      // A share is in the window once, and never after it matured.
      const k = e.commitment.toString('hex');
      if (inWindow.has(k)) return fail('pay_share_repeat');
      if (this.matured.has(k)) return fail('pay_share_matured');
      inWindow.add(k);
    }
    const maturing = new Set();
    for (const c of pay.matured) {
      if (!isDigest(c)) return fail('malformed:pay');
      const k = c.toString('hex');
      if (maturing.has(k)) return fail('pay_matured_repeat');
      if (inWindow.has(k)) return fail('pay_matured_in_window');
      if (!this.pending.has(k)) return fail('pay_matured_unknown');
      maturing.add(k);
    }
    // A pool commitment is the share maker's own choice, and the window is not the block
    // maker's: a colliding one must not make the block invalid. A fee is paid only to a pool
    // commitment that is no share of the window, no earlier fee's commitment in it, and not
    // matured or maturing; any other fee is not taken and stays in the share's own credit.
    const feePaid = new Set();
    const pools = new Set();
    pay.window.forEach((e, i) => {
      if (!e.feeBps) return;
      const k = e.poolCommitment.toString('hex');
      if (inWindow.has(k) || pools.has(k) || this.matured.has(k) || maturing.has(k)) return;
      pools.add(k);
      feePaid.add(i);
    });

    const checked = this.ledger.checkBlock(txs, counted, listed);
    if (!checked.ok) return checked;
    const height = this.ledger.height + 1;
    this.roll();
    const pot = this.potAt(height);
    const penalty = sizePenalty({ bytes: checked.bytes, median: sizeMedian(this.ledger.sizes), pot });
    if (penalty === null) return fail('block_size_limit');
    const hashBonus = this.hashBonusRho * pay.newWork;
    const levy = checked.items.reduce((sum, item) => item.pubs.reduce((s, pub) => s + pub.fee, sum), 0n);
    const released = this.release.get(height) ?? 0n;
    const total = pot + hashBonus + levy - penalty + released;

    const credits = this.#credits(pay.matured);
    const refused = this.ledger.creditsRefuse(credits);
    if (refused) return fail(refused);
    const unbound = bind ? bind(checked, credits) : null;
    if (unbound) return fail(unbound);
    // From here the block is being committed: nothing below may refuse it, and a fault is
    // marked as one (`qr_payout_state`), never a refusal.
    try {
      return this.#commit(checked, credits, pay, { height, pot, hashBonus, levy, penalty, released, total, maturing, feePaid });
    } catch (e) {
      throw new Error('qr_payout_state', { cause: e });
    }
  }

  #commit(checked, credits, pay, { height, pot, hashBonus, levy, penalty, released, total, maturing, feePaid }) {
    const applied = this.ledger.commitBlock(checked, credits);

    for (const k of maturing) {
      this.pending.delete(k);
      this.matured.add(k);
    }
    const add = (commitment, amount) => {
      if (amount > 0n) this.pending.set(commitment.toString('hex'), this.accrued(commitment) + amount);
    };
    creditByWork(total, pay.window).forEach(({ commitment, amount }, i) => {
      const e = pay.window[i];
      // A pool's fee comes out of the share's credit; together they collect exactly the credit.
      const fee = feePaid.has(i) ? (amount * BigInt(e.feeBps)) / 10_000n : 0n;
      add(commitment, amount - fee);
      if (fee > 0n) add(e.poolCommitment, fee);
    });
    this.release.delete(height);
    releaseParts(penalty).forEach((part, i) => {
      if (part > 0n) this.release.set(height + 1 + i, (this.release.get(height + 1 + i) ?? 0n) + part);
    });
    this.paid += total;
    const matured = credits.map((c, i) => ({ ...c, index: applied.credits[i] }));
    // newWork: the work of the shares the block committed for the first time, which the hash
    // bonus is paid on (the supply audit holds the bonus to it, supply.js).
    return { ...applied, matured, newWork: pay.newWork, total: { pot, hashBonus, levy, penalty, released, total } };
  }
}
