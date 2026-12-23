// Quantum-resistant coin rules: the share DAG and the credit windows of DINS (whitepaper section
// 5; docs/qr/QR-DESIGN.md section 26; owner rulings C-843, C-844).
//
// A share is a candidate block header with its coinbase inside the header's body root: the
// share's commitment, its tier, and for a share mined through a pool the fee rate and a
// commitment for the pool. A share's work is 2^tier. Each block commits the shares it has seen
// for the first time, the previous block's own header among them. Every node puts the committed
// shares on one line of credited work and pays each block's total across the most recent work
// on that line. Nothing here is the block maker's choice: the order of a block's shares, the
// windows and the credit follow from what the block commits. Which shares a block commits is
// not its maker's choice either (R163, Owner ruling SY-15 A, C-950): the block before named them
// as its seats, and the block commits the longest run of them its window holds.
import { H, DIGEST_LEN, need48 } from './suite.js';
import { QHEADER_LEN, decodeHeader, headerId, bodyRootFrom, seatRoot } from './block.js';
import { QR_REGTEST_BOOK } from './params.js';
import { CLEAR_WITNESS, REAL_POW, HASH_AHEAD, HASH_AHEAD_DROP } from './ledger.js';

// A block pays the most recent credited work up to 8 times its own target work (C-844).
export const WINDOW_BLOCKS = 8n;
// The share floor: the lowest tier at which a block's worth of work is at most 128 floor
// shares (C-844). It follows from the block's own target; there is no other state.
export const FLOOR_SHARES = 128n;
// A share builds on one of the last SHARE_VALID_BLOCKS blocks (C-845: as many as the payout
// window is long, so a block maker gains nothing by leaving a share out). Since a block seats the
// shares the next one commits (R163, SY-15 A), the blocks that may commit a share are seven: the
// second to the eighth after the one it builds on (one seats it, the next commits it).
export const SHARE_VALID_BLOCKS = 8;
// A block commits at most this many new shares, and less new share work than its window (the
// work is checked in checkShares). Both keep every committed share inside the windows of the
// block that commits it: with a whole window of new work, the first of it would be final
// before any block had paid it. A share that does not fit waits for the next block. The count
// is what a window holds in floor shares (C-845).
export const MAX_BLOCK_SHARES = Number(WINDOW_BLOCKS * FLOOR_SHARES);
// How many shares' headers are offered at once to a hash that makes several on more than one
// core (HASH_AHEAD, ledger.js), ahead of their checks. Each share has its own RandomX key, so
// the hashes of a block's shares are independent. The round is small so that a list with a
// share that misses its work costs no more than this many hashes less one beyond what the
// checks made one at a time would have cost.
export const SHARE_AHEAD = 4;
// A header, a block's or a share's, may run this far ahead of the clock of the node that
// checks it (as in v12), and no further.
export const HEADER_AHEAD_MS = 15_000n;
// The public list of pool fee rates, in basis points; no fee is 0 (C-844).
export const POOL_FEE_RATES_BPS = Object.freeze([50, 100, 150, 200]);

export const COINBASE_LEN = 99;
const ZERO = Buffer.alloc(DIGEST_LEN);

// floor(sqrt(n)) for a non-negative bigint.
function isqrt(n) {
  if (n < 2n) return n;
  let x = 1n << BigInt(Math.ceil(n.toString(2).length / 2));
  for (;;) {
    const y = (x + n / x) >> 1n;
    if (y >= x) return x;
    x = y;
  }
}

// 2^(2^-k) for k = 1 to 16, scaled by 2^64 and rounded down: each is the integer square root of
// the one before. Whole numbers only, so every node finds the same work for the same bits.
const ONE = 1n << 64n;
const ROOTS = [];
for (let k = 0, r = 2n * ONE; k < 16; k++) {
  r = isqrt(r * ONE);
  ROOTS.push(r);
}

// The target work of a block, in units (expected hashes), from its header bits: bits are a
// base-2 logarithm with 16 fraction bits, as in v12 (17.0 bits is 2^17 units). Below 2^63.
export const MAX_TIER = 62;
export function blockWork(bits) {
  if (!Number.isInteger(bits) || bits < 0 || bits >>> 16 > MAX_TIER) throw new Error('qr_bits');
  let m = ONE;
  for (let k = 0; k < 16; k++) if (bits & (0x8000 >> k)) m = (m * ROOTS[k]) >> 64n;
  return (m << BigInt(bits >>> 16)) >> 64n;
}

// The work of a share of tier t.
export function tierWork(tier) {
  if (!Number.isInteger(tier) || tier < 0 || tier > MAX_TIER) throw new Error('qr_tier');
  return 1n << BigInt(tier);
}

// The share floor for a block of these bits.
export function shareFloorTier(bits) {
  const work = blockWork(bits);
  let tier = 0;
  while (work > FLOOR_SHARES << BigInt(tier)) tier += 1;
  return tier;
}

// The highest tier a share of these bits may commit to: none is above the block target.
export function shareTopTier(bits) {
  const work = blockWork(bits);
  let tier = 0;
  while ((2n << BigInt(tier)) <= work) tier += 1;
  return tier;
}

// The commitments a coinbase claims, as hex: its share commitment, and its pool commitment when
// it pays a pool fee. Each is seen once in the DAG, so a block whose own coinbase claims one that a
// share it commits or seats claims is refused; a builder checks for that first (QPayout.candidate,
// `seat_conflict`; C-1005, SY-28 A item 5).
export function coinbaseCommitments(coinbase) {
  const out = [need48(coinbase?.commitment, 'commitment').toString('hex')];
  if (coinbase.feeBps) out.push(need48(coinbase.poolCommitment, 'pool_commitment').toString('hex'));
  return out;
}

// A coinbase: the share's commitment, its tier, its pool fee rate and the pool's commitment
// (all zero when no fee is paid). 99 bytes.
export function encodeCoinbase({ commitment, tier, feeBps = 0, poolCommitment = ZERO }) {
  tierWork(tier);
  if (feeBps !== 0 && !POOL_FEE_RATES_BPS.includes(feeBps)) throw new Error('qr_coinbase_fee');
  const b = Buffer.alloc(COINBASE_LEN);
  need48(commitment, 'commitment').copy(b, 0);
  b[48] = tier;
  b.writeUInt16LE(feeBps, 49);
  need48(poolCommitment, 'pool_commitment').copy(b, 51);
  return b;
}

export function decodeCoinbase(bytes) {
  if (!Buffer.isBuffer(bytes) || bytes.length !== COINBASE_LEN) throw new Error('qr_coinbase_len');
  return {
    commitment: Buffer.from(bytes.subarray(0, 48)),
    tier: bytes[48],
    feeBps: bytes.readUInt16LE(49),
    poolCommitment: Buffer.from(bytes.subarray(51)),
  };
}

export function coinbaseDigest(coinbase) {
  return H('coinbase', encodeCoinbase(coinbase));
}

// The tier a header commits to: the high byte of its nonce.
export function headerTier(header) {
  if (!Buffer.isBuffer(header) || header.length !== QHEADER_LEN) throw new Error('qr_header_len');
  return header[119];
}

// Does a proof-of-work hash meet `work` units? The hash, read as a whole number, times the
// work is below the size of the hash space.
export function meetsWork(hash, work) {
  if (!Buffer.isBuffer(hash) || hash.length < 16 || typeof work !== 'bigint' || work < 1n) throw new Error('qr_share_hash');
  return BigInt(`0x${hash.toString('hex')}`) * work < 1n << BigInt(8 * hash.length);
}

// A binary hash tree over share ids in order; the root of none is the empty leaf.
function listRoot(ids) {
  let level = ids;
  if (level.length === 0) return H('emptyLeaf');
  while (level.length > 1) {
    const next = [];
    for (let i = 0; i < level.length; i += 2) next.push(H('dagNode', level[i], level[i + 1] ?? H('emptyLeaf')));
    level = next;
  }
  return level[0];
}

// A block's DAG root: the previous block's DAG root and the shares this block commits for the
// first time, in ascending order of share id.
export function dagRootAfter(prevRoot, ids) {
  return H('dag', need48(prevRoot, 'dag_root'), listRoot(ids.map((id) => need48(id, 'share_id'))));
}

// What a share (or a block's own header share) is before any rule: its header read, its
// coinbase in its one form, and the body root its template and coinbase give.
// { ok: true, h, cb, digest } or { ok: false, reason }.
function readShare(share) {
  const fail = (reason) => ({ ok: false, reason });
  const isObject = (o) => o !== null && typeof o === 'object' && !Array.isArray(o);
  if (!isObject(share)) return fail('malformed:share');
  const { header, coinbase, template } = share;
  if (!isObject(coinbase) || !isObject(template) || Object.hasOwn(template, 'coinbase')) return fail('malformed:share');
  if (Object.keys(coinbase).some((k) => !['commitment', 'tier', 'feeBps', 'poolCommitment'].includes(k))) return fail('malformed:coinbase');
  try {
    const h = decodeHeader(header);
    const cb = decodeCoinbase(encodeCoinbase(coinbase));
    return { ok: true, h, cb, digest: bodyRootFrom({ ...template, coinbase: coinbaseDigest(cb) }) };
  } catch (e) {
    return fail(`malformed:${e.message}`);
  }
}

// Is each of these shares whole: its coinbase and template the ones under its own header?
// Told from the shares alone, at no hash of a header's work. true or false.
export function sharesWhole(shares) {
  if (!Array.isArray(shares)) return false;
  for (const share of shares) {
    if (share === null || typeof share !== 'object' || Object.keys(share).some((k) => !['header', 'coinbase', 'template'].includes(k))) return false;
    const s = readShare(share);
    if (!s.ok || !s.digest.equals(s.h.bodyRoot)) return false;
  }
  return true;
}

// Are these the shares a block on `parent` names? Told from the block alone: each share's
// coinbase and template are the ones under its own header, the shares are in ascending order
// of id, and with the parent's own header share they give the DAG root `dagRoot` on the
// parent's. parentRoot: the DAG root the parent committed to (zero for genesis); parentShare:
// the parent's id, null for genesis. Whether each share is valid is not asked here.
// null, or { reason, index }.
export function sharesNamed(shares, dagRoot, parentRoot, parentShare) {
  const fail = (reason, index = -1) => ({ reason, index });
  if (!Array.isArray(shares)) return fail('malformed:shares');
  if (shares.length > MAX_BLOCK_SHARES) return fail('block_share_count');
  const ids = [];
  for (let i = 0; i < shares.length; i++) {
    if (shares[i] === null || typeof shares[i] !== 'object' || Object.keys(shares[i]).some((k) => !['header', 'coinbase', 'template'].includes(k))) return fail('malformed:share', i);
    const s = readShare(shares[i]);
    if (!s.ok) return fail(s.reason, i);
    if (!s.digest.equals(s.h.bodyRoot)) return fail('share_coinbase', i);
    const id = headerId(shares[i].header);
    if (i > 0 && Buffer.compare(ids[i - 1], id) >= 0) return fail('share_order', i);
    ids.push(id);
  }
  if (parentShare !== null) {
    const at = ids.findIndex((id) => Buffer.compare(id, parentShare) > 0);
    ids.splice(at < 0 ? ids.length : at, 0, parentShare);
  }
  try {
    return dagRootAfter(parentRoot, ids).equals(need48(dagRoot, 'dag_root')) ? null : fail('dag_root');
  } catch (e) {
    return fail(`malformed:${e.message}`);
  }
}

// The sum over d' = 1 to d of min(d', top): the weight of the first d units of a window that
// is averaged over a finder's share of `top` units.
function ramp(d, top) {
  if (d <= 0n) return 0n;
  if (d <= top) return (d * (d + 1n)) / 2n;
  return (top * (top + 1n)) / 2n + (d - top) * top;
}

const hex = (b) => b.toString('hex');

export class ShareDag {
  // How far the check of the last block came (checkBlock). Not part of the DAG's state: a DAG
  // read back from a store is the DAG that was written.
  #stage = null;
  get stage() {
    return this.#stage;
  }

  // book: the network's book id. genesis: { id, bits, timeMs } of its genesis header.
  // shareHash(header) -> the proof-of-work hash of a 128-byte header (ShearHash on a network).
  // bitsRule(parent, timeMs) -> the bits a header that builds on `parent` ({ id, height, bits,
  // timeMs }) at `timeMs` must carry (the difficulty rule), or null when that time is not
  // allowed after that parent. now(): the clock of the node that checks, Unix ms; no header
  // more than 15 s ahead of it is taken, a block's or a share's.
  constructor({ book, genesis, shareHash, bitsRule, now, ...other } = {}) {
    if (typeof shareHash !== 'function' || typeof bitsRule !== 'function' || typeof now !== 'function' || Object.keys(other).length > 0) throw new Error('qr_dag');
    if (!genesis || typeof genesis.timeMs !== 'bigint') throw new Error('qr_dag_genesis');
    blockWork(genesis.bits);
    // A developer stand-in for the proof of work is for the developer network only.
    if (shareHash[CLEAR_WITNESS] && !need48(book, 'book').equals(QR_REGTEST_BOOK)) throw new Error('qr_dag_dev_hash');
    // Every other network takes ShearHash (pow.js) and nothing else.
    if (shareHash[REAL_POW] !== true && !need48(book, 'book').equals(QR_REGTEST_BOOK)) throw new Error('qr_dag_real_pow');
    this.book = need48(book, 'book');
    this.shareHash = shareHash;
    this.bitsRule = bitsRule;
    this.now = now;
    // The newest blocks, oldest first: the tip and the seven before it are what a share may
    // build on.
    this.blocks = [{ id: need48(genesis.id, 'genesis'), height: 0, bits: genesis.bits, timeMs: genesis.timeMs }];
    this.root = ZERO;
    // The line of credited work: the shares not yet final, in line order, each with the
    // number of units before it. `end` is the number of units on the line; the first
    // `frontier` of them are final and are never paid again.
    this.line = [];
    this.end = 0n;
    this.frontier = 0n;
    // The tip's own header share, already on the line and committed by the next block's root.
    this.tipShare = null;
    // The tip's seats: the shares the next block must commit, as { id, work, hash }, in
    // ascending order of id (checkSeats). Genesis names none.
    this.seats = [];
    // Every share commitment and pool commitment ever committed.
    this.commitments = new Set();
    // The id and the hash of each committed share whose parent is still one of `blocks`. A
    // share on an older parent is refused as stale, so its id and hash are not kept; `marksOf`
    // names them by parent, to drop them with it.
    this.ids = new Set();
    this.hashes = new Set();
    this.marksOf = new Map();
  }

  get tip() {
    return this.blocks[this.blocks.length - 1];
  }

  // Everything a block can change in the DAG, as plain values (state_codec.js), and back.
  // dump() gives the live values, to be encoded at once; load() takes a decoded copy.
  dump() {
    const { blocks, root, line, end, frontier, tipShare, seats, commitments, ids, hashes, marksOf } = this;
    return { blocks, root, line, end, frontier, tipShare, seats, commitments, ids, hashes, marksOf };
  }

  load(d) {
    const ok = d !== null && typeof d === 'object' && Array.isArray(d.blocks) && d.blocks.length >= 1 && d.blocks.length <= SHARE_VALID_BLOCKS && Buffer.isBuffer(d.root)
      && Array.isArray(d.line) && typeof d.end === 'bigint' && typeof d.frontier === 'bigint' && [d.commitments, d.ids, d.hashes].every((x) => x instanceof Set) && d.marksOf instanceof Map
      && Array.isArray(d.seats) && d.seats.length <= MAX_BLOCK_SHARES;
    if (!ok) throw new Error('qr_dag_load');
    Object.assign(this, { blocks: d.blocks, root: d.root, line: d.line, end: d.end, frontier: d.frontier, tipShare: d.tipShare ?? null, seats: d.seats, commitments: d.commitments, ids: d.ids, hashes: d.hashes, marksOf: d.marksOf });
  }

  // A share or a block header against the rules every share keeps: { ok, reason } or
  // { ok: true, id, hash, entry }. parent: the block it builds on. `fresh` holds what earlier
  // shares of the same block took.
  // The `fresh` contract (the same for shareBefore and checkShares): a Set of marks, as
  // text, that the shares checked before this one in the same block (and the block's own
  // header) took and the DAG does not hold yet: a share id (hex), its hash (`h:` and hex),
  // its commitment and pool commitment (`c:` and hex): what a share returns in `marks`. It is only
  // read here (`has`): a mark in it counts as taken, exactly as one in the DAG does. The
  // caller adds an admitted share's `marks` to it before the next share is checked
  // (checkShares, checkBlock), and no one else writes to it. A caller with one share and
  // no block around it passes an empty set, or none (shareBefore): the share is then
  // judged against the DAG alone. It is never kept: it lives for one check of one block.
  // known: hashes already made of shares this DAG checked as seats, by id (hex): a share's
  // id is the hash of its header, so the same id is the same header and the same hash.
  #admit(share, parent, fresh, ahead = 'share_time_ahead', hashed = true, known = null, worked = false) {
    const fail = (reason) => ({ ok: false, reason });
    const read = readShare(share);
    if (!read.ok) return read;
    const { header } = share;
    const { h, cb, digest } = read;
    // A header from the future is not taken yet. It may be offered again when its time has
    // come: the clock is the node's, and the same header is in time for every node later.
    const now = this.now();
    if (typeof now !== 'bigint') throw new Error('qr_dag_clock');
    // (`worked`: a share that comes by itself, not in a block. It is said to be early once its
    // hash shows its work.)
    const late = h.timeMs > now + HEADER_AHEAD_MS;
    if (late && !worked) return fail(ahead);
    // The commitment, the tier and the fee are inside the hash: the coinbase is under the
    // header's body root and the tier is the nonce's high byte.
    if (!digest.equals(h.bodyRoot)) return fail('share_coinbase');
    if (headerTier(header) !== cb.tier) return fail('share_tier');
    const bits = this.bitsRule(parent, h.timeMs);
    if (bits === null) return fail('share_time');
    if (h.bits !== bits) return fail('share_bits');
    if (cb.tier < shareFloorTier(h.bits)) return fail('share_floor');
    if (cb.tier > shareTopTier(h.bits)) return fail('share_tier_high');
    if (cb.commitment.equals(ZERO)) return fail('share_commitment');
    if (cb.feeBps === 0 ? !cb.poolCommitment.equals(ZERO) : cb.poolCommitment.equals(ZERO) || cb.poolCommitment.equals(cb.commitment)) return fail('share_pool_commitment');
    const id = headerId(header);
    // What the share shows without its hash is looked up before the hash is made: the hash
    // is the dear part, and a share copied from a block or from the open costs none.
    const taken = (set, k) => set.has(k) || fresh.has(k);
    if (taken(this.ids, hex(id))) return fail('share_repeat');
    if (taken(this.commitments, `c:${hex(cb.commitment)}`)) return fail('share_commitment_seen');
    if (cb.feeBps !== 0 && taken(this.commitments, `c:${hex(cb.poolCommitment)}`)) return fail('share_pool_commitment_seen');
    // (Asked only for what a share shows without its hash: shareBefore.)
    if (!hashed) return { ok: true, id };
    let hash = known?.get(hex(id));
    if (hash === undefined) try {
      hash = this.shareHash(header);
    } catch {
      // No digest could be made here. That is this node's fault, not a verdict on the share.
      return fail('pow_error');
    }
    if (taken(this.hashes, `h:${hex(hash)}`)) return fail('share_repeat');
    if (!meetsWork(hash, tierWork(cb.tier))) return fail('share_work');
    if (late) return fail(ahead);
    const marks = [hex(id), `h:${hex(hash)}`, `c:${hex(cb.commitment)}`];
    if (cb.feeBps !== 0) marks.push(`c:${hex(cb.poolCommitment)}`);
    const entry = { commitment: cb.commitment, work: tierWork(cb.tier) };
    if (cb.feeBps !== 0) Object.assign(entry, { feeBps: cb.feeBps, poolCommitment: cb.poolCommitment });
    return { ok: true, id, hash, h, entry, marks, seen: { parent: hex(parent.id), marks: marks.slice(0, 2) } };
  }

  // What one share shows before its hash is made, against the DAG as it stands: everything
  // checkShares looks at for one share up to the hash, and nothing after. { ok: true, id }
  // (its hash may still fail it) or { ok: false, reason }. No hash is made and nothing is
  // changed, so a node can ask this of any share, at no cost worth counting. `fresh`: see
  // #admit; it is read and not written.
  // alone: the share came by itself from a peer (SharePool.before). Its time by this node's
  // clock is then not looked at here: a peer is told it only once the hash shows the work.
  // Without it (a pool, of a rig's frame) a share too early is refused at once, for no hash.
  shareBefore(share, fresh = new Set(), alone = false) {
    const fail = (reason) => ({ ok: false, reason });
    let prev;
    try {
      prev = decodeHeader(share?.header).prev;
    } catch (e) {
      return fail(`malformed:${e.message}`);
    }
    if (Object.keys(share).some((k) => !['header', 'coinbase', 'template'].includes(k))) return fail('malformed:share');
    const parent = this.blocks.slice(-SHARE_VALID_BLOCKS).find((b) => b.id.equals(prev));
    if (!parent) return fail('share_stale');
    const s = this.#admit(share, parent, fresh, 'share_time_ahead', false, null, alone);
    return s.ok ? { ok: true, id: s.id } : fail(s.reason);
  }

  // The shares a block of target `bits` on the tip commits besides the tip's own header, against
  // the DAG as it stands, changing nothing: each { header, coinbase, template }, in ascending
  // order of share id. `template` is the rest of what a header's body root covers (block.js
  // bodyRootFrom), without the coinbase. None of this depends on the block's own header, so a
  // miner's template is made from it. `fresh` holds what the block's own header took.
  // Returns { ok: false, reason, index } or { ok: true, dagRoot, newWork, matured, ... }:
  // the block's DAG root, the work committed for the first time and the commitments that have
  // left every window.
  // alone: this is one share that came by itself, in no block (#admit `worked`).
  checkShares(shares, bits, fresh = new Set(), known = null, alone = false) {
    const fail = (reason, index = -1) => ({ ok: false, reason, index });
    if (!Array.isArray(shares)) return fail('malformed:shares');
    if (shares.length > MAX_BLOCK_SHARES) return fail('block_share_count');
    const windowWork = WINDOW_BLOCKS * blockWork(bits);
    let addedWork = 0n;
    const tip = this.tip;
    const recent = this.blocks.slice(-SHARE_VALID_BLOCKS);
    const added = [];
    let last = null;
    for (let i = 0; i < shares.length; i++) {
      const share = shares[i];
      let prev;
      try {
        prev = decodeHeader(share?.header).prev;
      } catch (e) {
        return fail(`malformed:${e.message}`, i);
      }
      if (Object.keys(share).some((k) => !['header', 'coinbase', 'template'].includes(k))) return fail('malformed:share', i);
      const parent = recent.find((b) => b.id.equals(prev));
      if (!parent) return fail('share_stale', i);
      const s = this.#admit(share, parent, fresh, 'share_time_ahead', true, known, alone);
      if (!s.ok) return fail(s.reason, i);
      if (last && Buffer.compare(last, s.id) >= 0) return fail('share_order', i);
      last = s.id;
      // Less than a window of new work: every unit of it is then in a window of this block.
      addedWork += s.entry.work;
      if (addedWork >= windowWork) return fail('block_share_work', i);
      s.marks.forEach((m) => fresh.add(m));
      added.push(s);
    }
    // The shares this block's root commits for the first time: the tip's own header share,
    // which is on the line already, and the new ones, in ascending order of id.
    const ids = added.map((s) => s.id);
    if (this.tipShare) {
      const at = ids.findIndex((id) => Buffer.compare(id, this.tipShare.id) > 0);
      ids.splice(at < 0 ? ids.length : at, 0, this.tipShare.id);
    }
    const dagRoot = dagRootAfter(this.root, ids);

    // The line after the new shares; the finder's own share follows them.
    let end = this.end;
    const line = [...this.line];
    for (const s of added) {
      line.push({ ...s.entry, start: end });
      end += s.entry.work;
    }
    // One window ends with each unit of the finder's share (units end + 1 to end + top), and
    // holds the windowWork units up to and with that unit. So unit number base + d of the
    // line is in min(d, top) of the windows, and the units up to `base` are in none. Units
    // that were final before stay final: the frontier never moves back.
    const base = end - windowWork + 1n;
    const frontier = base > this.frontier ? base : this.frontier;
    const matured = [];
    const kept = [];
    for (const e of line) {
      if (e.start + e.work > frontier) {
        kept.push(e);
        continue;
      }
      matured.push(e.commitment);
      if (e.feeBps) matured.push(e.poolCommitment);
    }
    const newWork = addedWork + (this.tipShare ? this.tipShare.work : 0n);
    return { ok: true, dagRoot, newWork, matured, kept, end, base, frontier, windowWork, tip, seen: added.map((s) => s.seen) };
  }

  // The tip's seats a block of target `bits` on the tip must commit: the longest run of them,
  // in their order, whose work is less than the block's window (the bound checkShares holds
  // every block to). The rest the block may seat again.
  seatsOwed(bits) {
    const window = WINDOW_BLOCKS * blockWork(bits);
    const owed = [];
    let work = 0n;
    for (const s of this.seats) {
      if (work + s.work >= window) break;
      work += s.work;
      owed.push(s);
    }
    return owed;
  }

  // The seats a block on the tip names (R163, Owner ruling SY-15 A, C-950): the shares the next
  // block must commit, each { header, coinbase, template }, in ascending order of id, at most as
  // many as a block commits. Each must be one the next block can commit whatever that block is:
  // it builds on a block that is still among the recent ones after this block (not the oldest a
  // share may build on now, since this block moves them on by one; never this block itself,
  // which a share named in it cannot build on), and it keeps every rule of a share against the
  // DAG as it will stand after this block. `fresh` holds what this block takes, its own header
  // and the shares it commits (checkBlock, checkShares): it is read here and not written, since
  // a seat is not committed by the block that names it. No bound on work: the next block
  // commits as many as its own window holds (seatsOwed).
  // { ok: false, reason, index } or { ok: true, seats: [{ id, work, hash }] }.
  checkSeats(seats, fresh = new Set()) {
    // The headers of the round in hand that were offered ahead. A list that stops in a round
    // gives them back (#unasked): a list that is taken has asked for every one.
    let round = [];
    try {
      const r = this.#checkSeats(seats, fresh, (offered) => { round = offered; });
      if (!r.ok) this.#unasked(round);
      return r;
    } catch (e) {
      this.#unasked(round);
      throw e;
    }
  }

  #checkSeats(seats, fresh, offered) {
    const fail = (reason, index = -1) => ({ ok: false, reason, index });
    if (!Array.isArray(seats)) return fail('malformed:seats');
    if (seats.length > MAX_BLOCK_SHARES) return fail('seat_count');
    const taken = new Set(fresh);
    const recent = this.blocks.slice(-(SHARE_VALID_BLOCKS - 1));
    const out = [];
    let last = null;
    for (let i = 0; i < seats.length; i++) {
      if (i % SHARE_AHEAD === 0) offered(this.#ahead(seats, i, recent, taken));
      const seat = seats[i];
      let prev;
      try {
        prev = decodeHeader(seat?.header).prev;
      } catch (e) {
        return fail(`malformed:${e.message}`, i);
      }
      if (Object.keys(seat).some((k) => !['header', 'coinbase', 'template'].includes(k))) return fail('malformed:seat', i);
      const parent = recent.find((b) => b.id.equals(prev));
      if (!parent) return fail('seat_stale', i);
      const s = this.#admit(seat, parent, taken);
      if (!s.ok) return fail(`seat:${s.reason}`, i);
      if (last && Buffer.compare(last, s.id) >= 0) return fail('seat_order', i);
      last = s.id;
      s.marks.forEach((m) => taken.add(m));
      out.push({ id: s.id, work: s.entry.work, hash: s.hash });
    }
    return { ok: true, seats: out };
  }

  // The next round of seats, from `from`, is offered to the hash's several-core way where it
  // has one (HASH_AHEAD, ledger.js): the headers of those that pass all a share shows without
  // its hash, as the checks stand at the round's start, and only where there are two or more.
  // It gives nothing back and it decides nothing: each seat is then checked as it always
  // was, and reads its hash from the hash itself. A way that fails made nothing. Returns the
  // headers it offered.
  #ahead(seats, from, recent, taken) {
    const ahead = this.shareHash[HASH_AHEAD];
    if (typeof ahead !== 'function') return [];
    const headers = [];
    for (let j = from; j < seats.length && j < from + SHARE_AHEAD; j++) {
      try {
        const seat = seats[j];
        const { prev } = decodeHeader(seat.header);
        const parent = recent.find((b) => b.id.equals(prev));
        if (parent && this.#admit(seat, parent, taken, undefined, false).ok) headers.push(seat.header);
      } catch {
        // Its own check says what is wrong with it.
      }
    }
    if (headers.length < 2) return [];
    try {
      ahead(headers);
    } catch {
      // Nothing was made: each is hashed by itself.
      return [];
    }
    return headers;
  }

  // A list stopped in a round whose headers were offered ahead: the hash is told which, and
  // keeps no longer those it made ahead and was never asked for (HASH_AHEAD_DROP, ledger.js).
  // The seats after the one refused were hashed with it and never checked. Hashed one at a
  // time they would not have been hashed, so the node must hold no hash of them: held, the
  // same seats would be answered sooner the next time, and the time would tell that this
  // node had seen them. It decides nothing, and a hash without the mark keeps what it will.
  #unasked(headers) {
    const drop = this.shareHash[HASH_AHEAD_DROP];
    if (headers.length === 0 || typeof drop !== 'function') return;
    try {
      drop(headers);
    } catch {
      // The verdict stands as it was.
    }
  }

  // Check a block against the DAG as it stands, changing nothing. block: { header, coinbase,
  // template, shares, seats }: the block's own header share, the shares it commits (checkShares)
  // and the shares it names for the next block (checkSeats). It commits exactly the tip's seats
  // its window holds (seatsOwed): no other share, none fewer (share_seats).
  // Returns { ok: false, reason, index } (index: the share at fault, -1 for the block), or
  // { ok: true, id, dagRoot, pay } with the block's pay statement for the payout: the window
  // (each share's weight in this block's windows, the finder's own last), the work committed
  // for the first time, and the commitments that have left every window.
  checkBlock(block) {
    const fail = (reason, index = -1) => ({ ok: false, reason, index });
    // (`next`, the list a block names for the next one, is the payout's and the node's to check,
    // block.js nextListFault: the DAG reads nothing of it.)
    if (!block || !Array.isArray(block.shares) || !Array.isArray(block.seats) || Object.keys(block).some((k) => !['header', 'coinbase', 'template', 'shares', 'seats', 'next'].includes(k))) return fail('malformed:block');
    const tip = this.tip;
    const fresh = new Set();
    // How far the check of the last block came (read by the node, which keeps what a block
    // was refused for: node.js #remember): 'head' until its seats are looked at (its own
    // header and parts, its shares: nothing of a seat has been read), 'seats' while they
    // are judged, in order, 'rest' after. It decides nothing here.
    this.#stage = 'head';
    // The block's own header first: its proof of work is the cheapest thing to check.
    const mine = this.#admit(block, tip, fresh, 'block_time_ahead');
    if (!mine.ok) return fail(mine.reason);
    if (!mine.h.prev.equals(tip.id)) return fail('block_prev');
    // A block is a share whose same hash also meets the block target.
    if (!meetsWork(mine.hash, blockWork(mine.h.bits))) return fail('block_work');
    mine.marks.forEach((m) => fresh.add(m));

    // The shares the tip seated, as many as this block's window holds, and no other.
    const owed = this.seatsOwed(mine.h.bits);
    if (block.shares.length !== owed.length) return fail('share_seats');
    for (let i = 0; i < owed.length; i++) {
      let id;
      try {
        id = headerId(block.shares[i]?.header);
      } catch (e) {
        return fail(`malformed:${e.message}`, i);
      }
      if (!id.equals(owed[i].id)) return fail('share_seats', i);
    }
    const shares = this.checkShares(block.shares, mine.h.bits, fresh, new Map(owed.map((s) => [hex(s.id), s.hash])));
    if (!shares.ok) return shares;
    const { dagRoot, newWork, matured, kept, end, base, frontier, windowWork } = shares;
    if (!block.template.dagRoot.equals(dagRoot)) return fail('dag_root');
    // The seats it names for the next block, under its template.
    this.#stage = 'seats';
    const seated = this.checkSeats(block.seats, fresh);
    if (!seated.ok) return seated;
    if (!Buffer.isBuffer(block.template.seatRoot) || !seatRoot(seated.seats.map((s) => s.id)).equals(block.template.seatRoot)) return fail('seat_root');
    this.#stage = 'rest';

    const top = mine.entry.work;
    const window = [];
    let paid = 0n;
    for (const e of kept) {
      const from = e.start > frontier ? e.start : frontier;
      const weight = ramp(e.start + e.work - base, top) - ramp(from - base, top);
      paid += weight;
      const { start: _, work: __, ...who } = e;
      window.push({ ...who, work: weight });
    }
    // The finder's own share takes its own units in these windows and all the work the line
    // does not hold (a young chain, or a window that would reach behind the frontier). The
    // weights add up to top x windowWork, so the block pays exactly its total.
    window.push({ ...mine.entry, work: top * windowWork - paid });
    return {
      ok: true,
      id: mine.id,
      dagRoot,
      pay: { window, newWork, matured },
      next: {
        block: { id: mine.id, height: tip.height + 1, bits: mine.h.bits, timeMs: mine.h.timeMs },
        line: [...kept, { ...mine.entry, start: end }],
        end: end + top,
        frontier,
        tipShare: { id: mine.id, work: top },
        seats: seated.seats,
        marks: [...fresh],
        seen: [mine.seen, ...shares.seen],
      },
    };
  }

  // Apply a block that checkBlock passed on this same DAG state.
  commitBlock(checked) {
    const { next, dagRoot } = checked;
    if (next.block.height !== this.tip.height + 1) throw new Error('qr_dag_commit');
    this.blocks.push(next.block);
    for (const { parent, marks } of next.seen) {
      if (!this.marksOf.has(parent)) this.marksOf.set(parent, []);
      this.marksOf.get(parent).push(...marks);
    }
    // This block's marks go in before the oldest block leaves: a share on that block may be
    // among them (it was the oldest a share could build on), and its id and hash go with it.
    for (const m of next.marks) (m.startsWith('c:') ? this.commitments : m.startsWith('h:') ? this.hashes : this.ids).add(m);
    if (this.blocks.length > SHARE_VALID_BLOCKS) {
      // No share can build on the block that leaves: what was kept to refuse repeats goes.
      const gone = hex(this.blocks.shift().id);
      for (const m of this.marksOf.get(gone) ?? []) (m.startsWith('h:') ? this.hashes : this.ids).delete(m);
      this.marksOf.delete(gone);
    }
    this.root = dagRoot;
    this.line = next.line;
    this.end = next.end;
    this.frontier = next.frontier;
    this.tipShare = next.tipShare;
    this.seats = next.seats;
  }
}
