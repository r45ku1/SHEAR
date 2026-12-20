// The node's share pool: the shares a node has seen that its next block can commit (QR-DESIGN
// section 34). Not consensus: a block is valid or not whatever any pool holds. The share DAG is
// the only judge: a share enters when the DAG would take it as the chain stands, beside the
// shares already held, and stays only while it still would.
import { headerId } from './block.js';
import { MAX_BLOCK_SHARES, WINDOW_BLOCKS, SHARE_VALID_BLOCKS, blockWork, tierWork, coinbaseCommitments } from './share_dag.js';

export const SHARE_POOL_MAX = 4 * MAX_BLOCK_SHARES;

const hex = (b) => b.toString('hex');

export class SharePool {
  constructor({ dag, max = SHARE_POOL_MAX } = {}) {
    if (!dag || typeof dag.checkShares !== 'function' || !Number.isSafeInteger(max) || max < 1) throw new Error('qr_share_pool');
    this.dag = dag;
    this.max = max;
    // What is held, by share id, oldest first: { share, id, marks, work }.
    this.held = new Map();
    // What the held shares show: ids, hashes and commitments, as the DAG marks them.
    this.marks = new Set();
  }

  get size() {
    return this.held.size;
  }

  has(id) {
    return this.held.has(hex(id));
  }

  get(id) {
    return this.held.get(hex(id))?.share ?? null;
  }

  // Every held share.
  all() {
    return [...this.held.values()].map((e) => e.share);
  }

  #drop(key) {
    const e = this.held.get(key);
    if (!e) return;
    e.marks.forEach((m) => this.marks.delete(m));
    this.held.delete(key);
  }

  // Take a share ({ header, coinbase, template }): { ok: true, id } or { ok: false, reason }.
  add(share) {
    const fail = (reason) => ({ ok: false, reason });
    if (share === null || typeof share !== 'object' || Array.isArray(share)) return fail('malformed:share');
    let id;
    try {
      id = headerId(share.header);
    } catch (e) {
      return fail(`malformed:${e.message}`);
    }
    if (this.held.has(hex(id))) return fail('share_known');
    // The DAG's own check of one share, beside everything held. The DAG asks whether a mark
    // is taken and adds the share's own: what is held is read where it is, not copied (a
    // full pool shows some 16,000 marks), and the share's marks are kept apart until it is in.
    const own = new Set();
    const fresh = { has: (m) => this.marks.has(m), add: (m) => own.add(m) };
    const checked = this.dag.checkShares([share], this.dag.tip.bits, fresh);
    if (!checked.ok) return fail(checked.reason);
    const marks = [...own];
    while (this.held.size >= this.max) this.#drop(this.held.keys().next().value);
    this.held.set(hex(id), { share, id, marks, work: tierWork(share.coinbase.tier) });
    marks.forEach((m) => this.marks.add(m));
    return { ok: true, id };
  }

  // What add() would say of a share before its hash is made: 'share_known', or what the DAG
  // sees in it without the hash (stale, a mark that is taken, a malformed or mis-set
  // share). { ok: true } when only the hash is left to check. Nothing is changed.
  before(share) {
    const fail = (reason) => ({ ok: false, reason });
    if (share === null || typeof share !== 'object' || Array.isArray(share)) return fail('malformed:share');
    let id;
    try {
      id = headerId(share.header);
    } catch (e) {
      return fail(`malformed:${e.message}`);
    }
    if (this.held.has(hex(id))) return fail('share_known');
    const checked = this.dag.shareBefore(share, { has: (m) => this.marks.has(m), add: () => {} });
    return checked.ok ? { ok: true } : fail(checked.reason);
  }

  // After the chain moved: keep what the DAG still takes (not yet committed, its parent still
  // one a share may build on). Returns how many were dropped.
  refresh() {
    const was = [...this.held.values()];
    this.held = new Map();
    this.marks = new Set();
    let dropped = 0;
    for (const e of was) if (!this.add(e.share).ok) dropped += 1;
    return dropped;
  }

  // The seats for a block of target `bits` on the tip that commits `committed` (R163, SY-15
  // A), whose next block has target `nextBits`: the held shares it does not commit, on a block
  // that is still recent for the next block, in ascending order of id, at most as many, and
  // less work, than a block may commit and than the next block's window holds (so the next
  // block commits them all: a block made long after its parent gives the next a lower target,
  // and a smaller window; Pool Share Auditor round 7 P3-1), and passed by the DAG as the
  // block's seats. The shares nearest the end of their life are taken first: those on the
  // oldest parent, then by id (C-1005, SY-28 A item 4: a share left out now may be too old for
  // a later block, and would go unpaid). Never a share that claims a commitment of `coinbase`,
  // the block's own, when given (C-1005, SY-28 A item 5: it would make the block invalid). Not
  // consensus: a block may seat any shares the DAG passes.
  selectSeats(bits, committed, coinbase = null, nextBits = bits) {
    const own = new Set(coinbase === null ? [] : coinbaseCommitments(coinbase));
    const [mine, next] = [blockWork(bits), blockWork(nextBits)];
    const window = WINDOW_BLOCKS * (next < mine ? next : mine);
    const fresh = new Set();
    if (!this.dag.checkShares(committed, bits, fresh).ok) return [];
    const skip = new Set(committed.map((s) => hex(headerId(s.header))));
    // Each recent block by its age: 0 the oldest a seat may still build on.
    const age = new Map(this.dag.blocks.slice(-(SHARE_VALID_BLOCKS - 1)).map((b, i) => [hex(b.id), i]));
    const parentOf = (e) => hex(e.share.header.subarray(4, 52));
    const byAge = [...this.held.values()].filter((e) => age.has(parentOf(e)) && !coinbaseCommitments(e.share.coinbase).some((c) => own.has(c))).sort((a, b) => age.get(parentOf(a)) - age.get(parentOf(b)) || Buffer.compare(a.id, b.id));
    const picked = [];
    let work = 0n;
    for (const e of byAge) {
      if (picked.length >= MAX_BLOCK_SHARES) break;
      if (skip.has(hex(e.id)) || work + e.work >= window) continue;
      picked.push(e);
      work += e.work;
    }
    picked.sort((a, b) => Buffer.compare(a.id, b.id));
    for (;;) {
      const seats = picked.map((e) => e.share);
      const checked = this.dag.checkSeats(seats, fresh);
      if (checked.ok || picked.length === 0) return checked.ok ? seats : [];
      picked.splice(checked.index >= 0 ? checked.index : picked.length - 1, 1);
    }
  }

  // The shares for a block of target `bits` on the tip: in ascending order of id, at most as
  // many, and less new work, than a block may commit, and passed by the DAG as one block's.
  select(bits) {
    const window = WINDOW_BLOCKS * blockWork(bits);
    const picked = [];
    let work = 0n;
    for (const e of this.held.values()) {
      if (picked.length >= MAX_BLOCK_SHARES) break;
      if (work + e.work >= window) continue;
      picked.push(e);
      work += e.work;
    }
    picked.sort((a, b) => Buffer.compare(a.id, b.id));
    for (;;) {
      const shares = picked.map((e) => e.share);
      const checked = this.dag.checkShares(shares, bits);
      if (checked.ok || picked.length === 0) return checked.ok ? shares : [];
      picked.splice(checked.index >= 0 ? checked.index : picked.length - 1, 1);
    }
  }
}
