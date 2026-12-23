// Quantum-resistant node: the mempool. It holds transactions the ledger would take in its next
// block. The ledger is the only judge: a transaction enters when the ledger passes it alone,
// stays while it still does, and a block's selection is checked by the ledger as a whole.
// The mempool is not consensus: a block is valid or not whatever any mempool holds.
import { sizeMedian, REPLACE_MIN_RAISE_RHO, REPLACE_MAX, MAX_FRESH_BLOCK_BYTES } from './params.js';
import { publicInputs } from './tx.js';
import { QBATCH_KIND, batchPublicInputs } from './batch.js';
import { QCLAIM_KIND } from './dins.js';
import { itemDigest, NEXT_DIGEST_BYTES } from './block.js';
import { SHOWN_MAX_MS } from './shown.js';

export const MEMPOOL_MAX_BYTES = 192 * 1024 * 1024;
// The most bytes of replaced copies kept for the askers their replacement is not shown to yet
// (QMempool.shown): what a fresh block may count. The oldest goes first.
export const MEMPOOL_ASIDE_MAX_BYTES = MAX_FRESH_BLOCK_BYTES;

// The public half of what may be replaced, a plain send or a wallet's batch: its spends (one for
// a send) and the digest that names the copy. null for any other kind (never replaced). Throws
// on a malformed one.
function replaceablePub(tx, book) {
  if (tx === null || typeof tx !== 'object') return null;
  if (tx.kind === undefined) {
    const pub = publicInputs(tx, book);
    return { kind: 'spend', spends: [pub], digest: pub.digest };
  }
  if (tx.kind === QBATCH_KIND) return { kind: QBATCH_KIND, ...batchPublicInputs(tx, book) };
  return null;
}

// Is `tx`, which shows the spend tags `shown`, a valid replacement of the waiting send or batch
// `old` ({ tx, keys, replaced }: its transaction, the tags it shows, how many copies came before
// it)? Whitepaper sections 3 and 4 (R99): a replacement is a plain send that shows exactly the
// waiting send's spend tags, dummies included; has the same number of outputs, none of them an
// output of the waiting copy; raises the levy by at least the minimum; and comes while the send
// has been replaced fewer than three times. A waiting batch is replaced the same way (Owner
// ruling C-1005, SY-28 A item 9): by a batch that shows exactly the same set of spend tags over
// all its spends, has as many spends and each spend as many outputs, none of them an output of
// the waiting batch, and raises the batch's levy by at least the minimum once for each spend
// (the levy rules of a batch, its cap and its floor, are the ledger's, checked after). null
// when it is; 'conflict' when it is no replacement at all (another spend of a tag that is
// waiting, a send for a batch or a batch for a send, the same body again, or a kind that is
// never replaced: a mining claim, a lock, a Reserve transaction); otherwise the replace_
// reason. Told from public halves alone: no proof is read (a bump needs a new proof, which the
// caller checks).
export function replacementFault(tx, shown, old, book) {
  const same = new Set(shown).size === shown.length && shown.length === old.keys.length && shown.every((k) => old.keys.includes(k));
  if (!same) return 'conflict';
  let pub;
  let was;
  try {
    pub = replaceablePub(tx, book);
    was = replaceablePub(old.tx, book);
  } catch {
    return 'conflict';
  }
  if (pub === null || was === null || pub.kind !== was.kind || pub.spends.length !== was.spends.length) return 'conflict';
  if (pub.digest.equals(was.digest)) return 'conflict';
  if (pub.spends.some((spend, i) => spend.cms.length !== was.spends[i].cms.length)) return 'replace_outputs';
  const wasCms = was.spends.flatMap((spend) => spend.cms);
  if (pub.spends.some((spend) => spend.cms.some((cm) => wasCms.some((c) => c.equals(cm))))) return 'replace_output_repeat';
  const levy = (p) => p.spends.reduce((sum, spend) => sum + spend.fee, 0n);
  if (levy(pub) < levy(was) + REPLACE_MIN_RAISE_RHO * BigInt(was.spends.length)) return 'replace_levy';
  if (old.replaced >= REPLACE_MAX) return 'replace_limit';
  return null;
}

// How many sends (and batches) the count of copies is kept for, the oldest forgotten first.
export const MEMPOOL_COPIES_MAX = 4096;
const tagKey = (keys) => [...keys].sort().join(',');
// The digest that names a copy of a plain send or of a batch (C-1005), or null for anything
// else (never replaced).
function sendDigest(tx, book) {
  try {
    return replaceablePub(tx, book)?.digest.toString('hex') ?? null;
  } catch {
    return null;
  }
}

// Builder policy, not consensus: the part of a block's room claims may take while other
// transactions wait is one in this many (select).
export const CLAIM_ROOM_DIVISOR = 2;

export class QMempool {
  // The copies of each send or batch this node took in the open (R99; C-1005),
  // by the tags it shows: each copy's digest, its number (0 for the
  // first, 1 for the first replacement) and since when it was in the open. Kept when a copy
  // leaves the mempool (mined, out to make room, given back by a reorg), so the count of three
  // is never begun again and a copy is always counted as the copy it is. What is held on a stem
  // (peer.js) is not counted.
  #copies = new Map();

  // The copies replaced here whose replacement is not shown to every asker yet: each entry as it
  // was held, with `by`, the entries that came in its place since ({ id, since }). They are not
  // held: no block of this node's own takes one, and nothing is judged by them but what is said
  // to an asker (shown).
  #aside = [];

  // How many times what is held has changed, and the pinned set as last walked with what it was
  // walked for (#pinned; PROT P3-2).
  #changes = 0;
  #pin = null;
  // The tip list's digests as a set, kept for the list it was made of (a new array for each
  // tip), so an offer looks the digest up once rather than reading the list (round 15 P3-2).
  #tipSet = null;

  // named: the digests the chain's tip named for the next block (R163; QNode hands in the
  // payout's list). The part of it the child can hold is pinned until the child is built
  // (C-1003; #pinned): no replacement and no richer transaction puts it out.
  // now(): the node's clock, ms.
  constructor({ ledger, maxBytes = MEMPOOL_MAX_BYTES, named = () => [], now = Date.now } = {}) {
    if (!ledger || typeof ledger.checkBlock !== 'function' || !Number.isSafeInteger(maxBytes) || maxBytes < 1 || typeof named !== 'function' || typeof now !== 'function') throw new Error('qr_mempool');
    this.ledger = ledger;
    this.now = now;
    this.tipNamed = named;
    this.maxBytes = maxBytes;
    this.asideMaxBytes = MEMPOOL_ASIDE_MAX_BYTES;
    // How many sends the record of copies holds (MEMPOOL_COPIES_MAX). A send still waiting here
    // is never forgotten, so the record may hold more while they wait.
    this.copiesMax = MEMPOOL_COPIES_MAX;
    // Called with each transaction that is held no more (peer.js: its list of what it has
    // seen answers for what the node holds), or null.
    this.onOut = null;
    // What is held: { tx, keys, bytes, fee, id, item, replaced }. `id` is the transaction's
    // digest, `item` its row of the ledger's check, `replaced` its number among the copies of
    // its send (copyNumber). Nothing depends on the order of arrival. `since` is for the lists
    // the node gives when asked (shown.js): when it came into the open here (ms; 0 for one a
    // block held, which every node has seen).
    this.entries = [];
    // Every nullifier a held transaction shows.
    this.keys = new Set();
    this.bytes = 0;
  }

  get size() {
    return this.entries.length;
  }

  // a pays more levy per byte than b.
  static #richer(a, b) {
    return a.fee * BigInt(b.bytes) > b.fee * BigInt(a.bytes);
  }

  // Most levy per byte first; equal rates in order of digest, never of arrival, so a block's
  // order tells nothing of when a node first saw a transaction.
  static #order(a, b) {
    if (QMempool.#richer(a, b)) return -1;
    if (QMempool.#richer(b, a)) return 1;
    return a.id < b.id ? -1 : a.id > b.id ? 1 : 0;
  }

  // The transaction of this digest (hex) that is held, or null. (A digest leaves the proof
  // out: whoever asks whether the same bytes are held compares the proof as well.)
  held(digest) {
    return this.entries.find((e) => e.id === digest)?.tx ?? null;
  }

  // What waits here as one asker may know it (shown.js). sees(e): is the entry
  // `e` ({ id, since }) shown to that asker by now? Every held entry shown to it, and a copy that
  // was shown to it and has been replaced, until one that took its place is shown: so an asker
  // sees one copy of a send change into another at one moment.
  shown(sees) {
    this.#trimAside();
    return [...this.entries.filter(sees), ...this.#aside.filter((e) => sees(e) && !e.by.some(sees))];
  }

  // The replaced copies still kept for an asker.
  get aside() {
    return [...this.#aside];
  }

  // Forget the replaced copies no asker is shown any more: the replacement has been in the open
  // for the longest wait. And the oldest of them past asideMaxBytes.
  #trimAside() {
    if (this.#aside.length === 0) return;
    const now = Number(this.now());
    this.#aside = this.#aside.filter((e) => !e.by.some((x) => now >= x.since + SHOWN_MAX_MS));
    let bytes = this.#aside.reduce((sum, e) => sum + e.bytes, 0);
    while (bytes > this.asideMaxBytes) bytes -= this.#aside.shift().bytes;
  }

  // What a held entry or one kept aside shows one of these tags: { id, since } of each.
  against(keys) {
    return [...this.entries, ...this.#aside].filter((e) => e.keys.some((k) => keys.includes(k))).map(({ id, since }) => ({ id, since }));
  }

  // What is held, most levy per byte first (the order a block takes it in). sees: what one asker
  // is shown of it (shown).
  byRate(sees = null) {
    return (sees === null ? [...this.entries] : this.shown(sees)).sort(QMempool.#order);
  }

  #drop(entry) {
    this.entries.splice(this.entries.indexOf(entry), 1);
    entry.keys.forEach((k) => this.keys.delete(k));
    this.bytes -= entry.bytes;
    this.#changes += 1;
    this.#out(entry.tx);
  }

  // A transaction is held no more, whatever the reason (out to make room, replaced, mined,
  // no longer taken): whoever answers for what the node holds is told (`onOut`, peer.js). It
  // decides nothing here, and a listener that fails changes nothing.
  #out(tx) {
    if (typeof this.onOut !== 'function') return;
    try {
      this.onOut(tx);
    } catch {
      // The mempool stands as it is.
    }
  }

  // The number of `tx` among the copies of its send (`keys`: the tags it shows) this node took
  // in the open: its own, if this copy was counted here; else one more than the last copy
  // counted. 0 for the first copy, and for what is no plain send or batch. A copy held on a
  // stem counts for nothing until it is taken in the open, so a node that held one counts as a
  // node that never did. sees: only the copies shown to one asker are counted (shown).
  copyNumber(tx, keys, sees = null) {
    const id = sendDigest(tx, this.ledger.book);
    const known = id === null ? undefined : this.#copies.get(tagKey(keys));
    if (!known) return 0;
    const counted = sees === null ? [...known.ids.keys()] : [...known.ids].filter(([d, { since }]) => sees({ id: d, since })).map(([d]) => d);
    return counted.includes(id) ? known.ids.get(id).n : counted.length;
  }

  // Count `tx` as a copy of its send: the mempool took it, in the open since `since`.
  noteCopy(tx, keys, since = Number(this.now())) {
    const id = sendDigest(tx, this.ledger.book);
    if (id === null) return;
    const k = tagKey(keys);
    // (Copies are numbered as they come, from 0, and none is forgotten alone: the next number
    // is how many there are.)
    const known = this.#copies.get(k) ?? { keys: [...keys], ids: new Map() };
    if (!known.ids.has(id)) known.ids.set(id, { n: known.ids.size, since });
    else known.ids.get(id).since = Math.min(known.ids.get(id).since, since);
    this.#copies.delete(k);
    if (this.#copies.size >= this.copiesMax) this.#forgetOne();
    this.#copies.set(k, known);
  }

  // Forget the oldest send that does not wait: none of its tags is in the mempool. A send still
  // waiting keeps its count, whatever comes.
  #forgetOne() {
    for (const [k, known] of this.#copies) {
      if (known.keys.some((t) => this.keys.has(t))) continue;
      this.#copies.delete(k);
      return;
    }
  }

  // Is `tx` a valid replacement of the one waiting send or batch it shows spend tags of
  // (replacementFault)? The held entry it replaces, or the reason it is refused: a spend of a
  // tag that is waiting and is no replacement is a conflict, and the first keeps the tag.
  // shown: the tags it shows (ledger.shows), which its caller has read already. null when
  // nothing that waits shows one of them.
  // sees: what the rule says where only what one asker is shown is held (`shown`): the answer an
  // asker may be given. What the node does goes by the rule over all it holds (add).
  replaceable(tx, shown, sees = null) {
    if (!Array.isArray(shown)) throw new Error('qr_mempool_shown');
    const waiting = (sees === null ? this.entries : this.shown(sees)).filter((e) => e.keys.some((k) => shown.includes(k)));
    if (waiting.length === 0) return null;
    if (waiting.length !== 1) return 'mempool_conflict';
    // A copy the tip named stays until the child is built (C-1003, PrA and PROT F1). Read
    // before any proof is checked, the pinned set is the one kept since the mempool last
    // changed (#pinned, PROT P3-2): an unproven copy costs a lookup, never a walk of its own.
    if (this.#pinned().has(waiting[0].id)) return 'replace_named';
    const fault = replacementFault(tx, shown, { ...waiting[0], replaced: this.copyNumber(tx, shown, sees) - 1 }, this.ledger.book);
    return fault === null ? waiting[0] : fault === 'conflict' ? 'mempool_conflict' : fault;
  }

  // Take a transaction: { ok: true } or { ok: false, reason }. The first transaction to show a
  // nullifier keeps it; a later one that shows it again is refused, never swapped in, unless
  // it is a valid replacement of a waiting send or batch (replaceable), which then takes its
  // place. since: that field of its entry, for one held before (afterReorg).
  add(tx, { since = this.now() } = {}) {
    const fail = (reason) => ({ ok: false, reason });
    // A conflict is found from the transaction's public half, before any proof is checked: a
    // spend of a coin the mempool already holds a spend of costs the node no verification,
    // unless it is a replacement, which costs one, at most three times a send or a batch.
    let shown = null;
    try {
      shown = this.ledger.shows(tx);
    } catch {
      // Malformed: the ledger's own check names the fault.
    }
    let replaces = null;
    if (shown && shown.some((k) => this.keys.has(k))) {
      replaces = this.replaceable(tx, shown);
      if (typeof replaces === 'string') return fail(replaces);
    }
    const checked = this.checkOffered(tx);
    if (!checked.ok) return fail(checked.reason);
    const item = checked.items[0];
    const pubs = item.pubs;
    const keys = pubs.flatMap((pub) => pub.nfs.map((nf) => nf.toString('hex')));
    if (keys.some((k) => this.keys.has(k) && !replaces?.keys.includes(k))) return fail('mempool_conflict');
    // A copy past the third is refused whatever became of the copies taken before it: out to
    // make room, or mined in a block a reorg left.
    const replaced = this.copyNumber(tx, keys);
    if (replaced > REPLACE_MAX) return fail('replace_limit');
    const entry = { tx, keys, bytes: checked.bytes, fee: pubs.reduce((sum, pub) => sum + pub.fee, 0n), id: itemDigest(tx, this.ledger.book).toString('hex'), item, replaced, since };
    if (entry.bytes > this.maxBytes) return fail('mempool_full');
    // When full, the transactions that pay least per byte make room, if the new one pays more.
    // The copy a replacement replaces makes its room first.
    const out = replaces ? [replaces] : [];
    let freed = replaces ? replaces.bytes : 0;
    // What is pinned is read only when room must be made.
    let poorest = null;
    while (this.bytes - freed + entry.bytes > this.maxBytes) {
      if (poorest === null) {
        const pinned = this.#pinned();
        poorest = [...this.entries].filter((e) => e !== replaces && !pinned.has(e.id)).sort((a, b) => QMempool.#order(b, a));
      }
      const low = poorest.shift();
      if (!low || !QMempool.#richer(entry, low)) return fail('mempool_full');
      out.push(low);
      freed += low.bytes;
    }
    // (With one put out for room goes the copy it replaced: the node holds no spend of that coin.)
    const spent = new Set(out.filter((e) => e !== replaces).flatMap((e) => e.keys));
    if (spent.size > 0) this.#aside = this.#aside.filter((e) => !e.keys.some((k) => spent.has(k)));
    // (Kept aside before it is dropped: whoever hears of the drop, `onOut`, finds it there.)
    this.#aside = this.#aside.filter((e) => e.id !== entry.id);
    if (replaces) this.#aside.push({ ...replaces, by: [] });
    for (const e of this.#aside) {
      if (e.keys.some((k) => keys.includes(k)) && !e.by.some((x) => x.id === entry.id && x.since === since)) e.by.push({ id: entry.id, since });
    }
    this.#trimAside();
    out.forEach((e) => this.#drop(e));
    this.entries.push(entry);
    this.noteCopy(tx, keys, since);
    keys.forEach((k) => this.keys.add(k));
    this.bytes += entry.bytes;
    this.#changes += 1;
    return { ok: true };
  }

  // What the tip's child holds, as a set of hex digests: pinned. It is exactly what the honest
  // child's builder takes (childHolds, the one function QNode.candidate builds the child with)
  // within the room that builder has (the median, never past the ledger's limit), the room for
  // its own list set aside first (ME round 8 P3-1, CA P2-1: no more and no other). A named
  // transaction the child does not hold is held as any other: a richer one may put it out and
  // a replacement may take its place (ME P2-1: else a miner who names a whole full mempool, for
  // a few bytes of its own block, shuts out every richer transaction and every bump for a
  // block).
  // The set is walked once for a tip's list, a room and the mempool as they stand, and kept
  // until one of them changes (PROT P3-2): a transaction offered, refused or not, then costs a
  // lookup (and the room, a median of 100 sizes), not a walk. Only what changes the mempool (a
  // transaction taken, one dropped, a reorg) or the room makes the next lookup walk again, and
  // a transaction is taken only once its proof is checked. The walk also reads the ledger (its
  // check of the child, and which anchors hold for the list after it); the ledger moves only
  // with a block, which gives the tip a new list (the payout's, a new array for each block), or
  // with a reorg, which changes the mempool. The walk reads no proof (QLedger.checkBlock
  // `held`; PROT round 9 P1-1, round 10): every held entry's, a Reserve one's included, was read
  // when it was taken, and a Reserve one's again after each block or reorg (afterBlock,
  // afterReorg), at the state the walk sees. So an offer that runs the walk before its own
  // proof is read (a conflict, replaceable) costs no proof check, even with the verifier memo
  // off (QNode.verifyAnew).
  #pinned() {
    const named = this.tipNamed();
    if (named.length === 0) return new Set();
    const room = Math.min(sizeMedian(this.ledger.sizes), this.ledger.blockBytesLimit());
    const kept = this.#pin;
    if (kept !== null && kept.named === named && kept.room === room && kept.changes === this.#changes) return kept.set;
    const holds = new Set(this.childHolds(named, room));
    const set = new Set(this.entries.filter((e) => holds.has(e.tx)).map((e) => e.id));
    this.#pin = { named, room, changes: this.#changes, set };
    return set;
  }

  // What the honest child holds of its parent's list `digests` within `room` bytes (builder
  // policy, not consensus; ME P3-1): the room for the child's own list first, a digest
  // (NEXT_DIGEST_BYTES) for each transaction the block after could take beside what the child
  // would hold within the whole room (select, which leaves those out), then the part of the list
  // that fits what is left (named). QNode.candidate builds the child with this and #pinned pins
  // what it returns, so what is pinned is what the honest child holds.
  // openBy: only what is in the open here since then or before (ms), for a job given to a
  // machine that is not the node's own (QNode.candidate); everything held unless given. A copy
  // replaced since then is in it in place of its replacement (#openSince).
  childHolds(digests, room, openBy = Infinity) {
    const due = this.named(digests, room, openBy);
    const reserve = NEXT_DIGEST_BYTES * this.select(room, due, openBy).length;
    return reserve === 0 ? due : this.named(digests, Math.max(0, room - reserve), openBy);
  }

  // What a block may be built of: everything held, or, given `openBy`, what waited here then.
  #openSince(openBy) {
    return openBy === Infinity ? this.entries : this.shown((e) => e.since <= openBy);
  }

  // What the child takes of the list `digests` within `room` bytes, before the ledger's check
  // (named): the list walked in its order, each held entry taken if it comes after the one taken
  // before it in the canonical order and fits within the room.
  #namedWalk(digests, room, openBy) {
    const byId = new Map(this.#openSince(openBy).map((e) => [e.id, e]));
    const picked = [];
    let bytes = 0;
    for (const d of digests) {
      const e = byId.get(d.toString('hex'));
      if (e === undefined || bytes + e.bytes > room) continue;
      if (picked.length > 0 && QMempool.#order(picked.at(-1), e) >= 0) continue;
      picked.push(e);
      bytes += e.bytes;
    }
    return picked;
  }

  // The transactions a block names for the next (R163): most levy per byte first, within
  // `limit` bytes (the median, above which a block pays a size penalty, unless told otherwise),
  // passed by the ledger as one block, and with anchors the block after next may still use
  // (that block holds them: C-1003, PROT F1). A transaction the ledger will not take beside the
  // others waits.
  // before: the transactions the next block holds already (its parent named them, R163): the
  // list is then for the block after that one, and leaves them out. Every held transaction
  // spends what no other held one does, so none of the rest conflicts with them.
  // A Reserve transaction whose rules move before the block after next (QLedger.reserveMoves:
  // one taken before the clock reached it, or one the tip named that the child does not hold
  // for want of room) is not named: it waits here and is judged again after the next block.
  // Nothing else waits for a rule. For room: a claim is one large proof, and when more claims
  // wait than a block holds they would, by the rate alone, keep every payment behind them out
  // of block after block. While other transactions wait, claims take at most one part in
  // CLAIM_ROOM_DIVISOR of the room; what the others do not use is still the claims'.
  // openBy: as childHolds has it.
  select(limit = sizeMedian(this.ledger.sizes), before = [], openBy = Infinity) {
    const named = (e) => !e.item.pubs.some((pub) => pub.reserve && this.ledger.reserveMoves(pub.mode));
    const byRate = this.#openSince(openBy).filter((e) => !before.includes(e.tx) && named(e) && this.ledger.anchorsHoldAhead(e.tx, e.item)).sort(QMempool.#order);
    // Claims keep to their part of the room on the first pass (CLAIM_ROOM_DIVISOR), so the
    // transactions behind them in the rate are reached; room those leave goes to the claims
    // passed over, in the same order. The list is then put back in the canonical order.
    const claimRoom = Math.floor(limit / CLAIM_ROOM_DIVISOR);
    const picked = [];
    const passed = [];
    let bytes = 0;
    let claimBytes = 0;
    for (const e of byRate) {
      if (bytes + e.bytes > limit) continue;
      const claim = e.tx.kind === QCLAIM_KIND;
      if (claim && claimBytes + e.bytes > claimRoom) {
        passed.push(e);
        continue;
      }
      picked.push(e);
      bytes += e.bytes;
      if (claim) claimBytes += e.bytes;
    }
    for (const e of passed) {
      if (bytes + e.bytes > limit) continue;
      picked.push(e);
      bytes += e.bytes;
    }
    picked.sort(QMempool.#order);
    for (;;) {
      const txs = picked.map((e) => e.tx);
      const checked = this.ledger.checkBlock(txs, null, 0, true);
      if (checked.ok) return txs;
      picked.splice(checked.index >= 0 ? checked.index : picked.length - 1, 1);
    }
  }

  // The part of the list a block's parent named (R163) that the block holds (Owner ruling
  // SY-27 A, C-1003: any part, in the order named): the list walked in its order, each
  // transaction this mempool holds taken if it comes after the one taken before it in the
  // canonical order (payout.js) and fits within `room` bytes, and what the ledger takes of them
  // as one block as it now stands. What is not held, out of order, over the room or no longer
  // valid is left out, and only that. The ledger checks held entries by its rules, not their
  // proofs again (checkBlock `held`), here and in select.
  named(digests, room = Infinity, openBy = Infinity) {
    const picked = this.#namedWalk(digests, room, openBy);
    for (;;) {
      const txs = picked.map((e) => e.tx);
      const checked = this.ledger.checkBlock(txs, null, 0, true);
      if (checked.ok) return txs;
      picked.splice(checked.index >= 0 ? checked.index : picked.length - 1, 1);
    }
  }

  // A transaction offered here or by a peer (the stem and the relay check): as the ledger judges
  // an offer (QLedger.checkOffered, held two blocks on at the soonest), unless the tip named it.
  // The next block holds what its parent named (R163), so a transaction the tip named is judged
  // by the next block's rules alone: one fetched for the tip's list, relayed late, or given back
  // by a reorg (round 14 P2-1).
  checkOffered(tx) {
    return this.tipNames(tx) ? this.ledger.checkBlock([tx]) : this.ledger.checkOffered(tx);
  }

  // Did the tip name this transaction for the next block? The digest leaves the proof out, so
  // a copy with another proof is named too: it is read in full (checkBlock) all the same.
  tipNames(tx) {
    const named = this.tipNamed();
    if (named.length === 0) return false;
    let digest;
    try {
      digest = itemDigest(tx, this.ledger.book);
    } catch {
      return false;
    }
    if (this.#tipSet?.list !== named) this.#tipSet = { list: named, set: new Set(named.map((d) => d.toString('hex'))) };
    return this.#tipSet.set.has(digest.toString('hex'));
  }

  // After the ledger went over to another branch: everything held is offered to the ledger
  // again as it now stands, and then the transactions of the blocks that were left
  // (`returned`), in their order. What the new chain already mined, or no longer takes, is not
  // held. Returns how many of `returned` are held.
  afterReorg(returned = []) {
    const held = this.entries;
    this.entries = [];
    this.keys = new Set();
    this.bytes = 0;
    this.#changes += 1;
    // (What the ledger takes no more, or what there is no room for now, is held no more.)
    // (What stays is in the open since it first was; what a left block held, every node saw.)
    for (const { tx, since } of held) if (!this.add(tx, { since }).ok) this.#out(tx);
    let back = 0;
    for (const tx of returned) if (this.add(tx, { since: 0 }).ok) back += 1;
    this.#asideOver();
    return back;
  }

  // After the ledger took a block: drop what it no longer takes (mined, spent by another
  // transaction, its anchor too old, or too large for the next block). Returns how many were
  // dropped. The proofs of what is held were checked on the way in and are not checked again:
  // only what a block can change is, the nullifiers and the anchors. A Reserve transaction is
  // the exception: whether the Reserve rules still take it (the epoch it must name, the ballot
  // it counts in and that ballot's counts) moves with the height, so it goes through the
  // ledger's whole check again.
  afterBlock() {
    const limit = this.ledger.blockBytesLimit();
    const stale = (e) => {
      if (e.bytes > limit) return true;
      if (e.item.pubs.some((pub) => pub.reserve)) return !this.ledger.checkBlock([e.tx]).ok;
      return this.ledger.stillTakes(e.item) !== null;
    };
    const gone = this.entries.filter(stale);
    gone.forEach((e) => this.#drop(e));
    this.#asideOver();
    return gone.length;
  }

  // The chain moved: a replaced copy it takes no more (its coin is spent in it, as every asker
  // sees) is kept aside no longer.
  #asideOver() {
    if (this.#aside.length === 0) return;
    const limit = this.ledger.blockBytesLimit();
    this.#aside = this.#aside.filter((e) => e.bytes <= limit && this.ledger.stillTakes(e.item) === null);
  }
}
