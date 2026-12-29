// Quantum-resistant node: the chain a node keeps (whitepaper sections 2 and 5; docs/qr/
// QR-DESIGN.md section 27). One object holds the ledger, the share DAG, the payout, the mempool
// and the store of blocks, and a block reaches all of them through acceptBlock or none of them.
// The pool is not consensus: a node takes a block on these rules alone and owns its tip.
import { isDeepStrictEqual } from 'node:util';
import { createHash } from 'node:crypto';
import { QLedger, CLEAR_WITNESS, REAL_VERIFIER, HASH_ANEW, HASH_AHEAD, HASH_AHEAD_LATER, HASH_AHEAD_DROP, blockBytes } from './ledger.js';
import { MAX_FRESH_BLOCK_BYTES, QR_REGTEST_BOOK, sizeMedian } from './params.js';
import { QPayout } from './payout.js';
import { ShareDag, encodeCoinbase, decodeCoinbase, coinbaseDigest, blockWork, meetsWork, sharesNamed, sharesWhole, HEADER_AHEAD_MS, MAX_BLOCK_SHARES, SHARE_VALID_BLOCKS } from './share_dag.js';
import { bitsRuleOf } from './difficulty.js';
import { QMempool } from './mempool.js';
import { SharePool } from './share_pool.js';
import { itemDigest, seatRoot, nextListFault, NEXT_DIGEST_BYTES } from './block.js';
import { blockBody, blockTxs, prunedTxs, decodeHeader, headerId, genesisHeader, genesisHeaderOf, genesisAllocation, genesisAllocRho, opensEmpty, bodyAllowed, bodyRootFrom, tierRoots, TEMPLATE_KEYS, pruneProofs, proofsPrunable, PROOF_PRUNE_DEPTH, QHEADER_LEN, headerBits } from './block.js';
import { MemoryStore } from './store.js';
import { encodeState, decodeState } from './state_codec.js';
import { supplyReplay, supplyHeader, replayHolds } from './supply.js';
import { noVerdict } from './verdict.js';

export { HEADER_AHEAD_MS };
// How far below its tip a node goes back for a heavier branch: as far as blocks keep their
// proofs, since a block whose proofs are gone cannot be checked again.
export const REORG_MAX_DEPTH = PROOF_PRUNE_DEPTH;
// The pruning job runs by itself whenever the tip has moved and when the node opens (owner
// order C-1194). Each run looks at no more blocks than this, and as many more as the tip just
// moved by: a node that is thousands of blocks behind with it (a store from before the job ran
// by itself, a long sync of whole bodies) catches up over the next blocks and never stops to
// rewrite them all at once.
export const PRUNE_STEP = 16;
// The blocks a node holds that are not on its chain: at most this many, and this many bytes.
// When there are more, the branch end with the least work behind it goes first.
export const SIDE_MAX_BLOCKS = 1024;
export const SIDE_MAX_BYTES = 128 * 1024 * 1024;
// How many blocks that failed their check are remembered by id.
const BAD_MEMO = 1024;
// A branch that could not be taken for a reason that is no verdict on it (a part dated ahead
// of the clock, a reason that can name a fault of this node) is not tried again on the same
// tip before this long has passed: each try is the way back to the fork and the branch
// judged, on the node's one thread. It is no verdict: the tip moving or the time passing
// lets it be tried again, and nothing is remembered past a restart.
export const REORG_AGAIN_MS = 30_000n;
const hex = (b) => b.toString('hex');
// A block's DINS credits as the node keeps them for wallets: the credits the block put in the
// claim tree, in their order there (payout.js), each a share commitment and its amount.
const creditsOf = (applied) => applied.matured.map(({ commitment, amount }) => ({ commitment, amount }));

// Headers this node has checked, in order, on a block it knows: each joins the one before it,
// has the difficulty the rule gives, and shows its work. Only a node makes one (checkHeaders,
// showWork), and it takes one back in place of bare headers (syncChain), so that a header is
// checked once.
class HeaderRun {
  constructor(base) {
    this.base = base;
    this.headers = [];
    this.chain = [];
    // The work of the first i + 1 headers.
    this.cum = [];
  }

  get length() {
    return this.headers.length;
  }

  get tip() {
    return this.chain.length ? this.chain[this.chain.length - 1] : this.base;
  }

  get work() {
    return this.cum.length ? this.cum[this.cum.length - 1] : 0n;
  }
}

// Headers in order that join and state their work, and have not all shown it
// (QNode.stateHeaders). It is no HeaderRun, and nothing that takes one takes it: it can only be
// gone on with, or have its work shown (QNode.showWork), which gives the HeaderRun when all of
// it is. Until then only the headers' own bytes are held, side by side.
const STATED_PAGE = 256;
class StatedRun {
  #pages = [];
  length = 0;
  work = 0n;
  // The places of the headers whose work is to be shown, heaviest first (null: the list may
  // still grow), and how many of them have shown it.
  order = null;
  shown = 0;

  constructor(base) {
    this.base = base;
    this.tip = base;
  }

  // block: the header as the next one builds on it.
  push(header, block) {
    const at = this.length % STATED_PAGE;
    if (at === 0) this.#pages.push(Buffer.allocUnsafeSlow(STATED_PAGE * QHEADER_LEN));
    header.copy(this.#pages[this.#pages.length - 1], at * QHEADER_LEN);
    this.length += 1;
    this.work += blockWork(block.bits);
    this.tip = block;
  }

  header(i) {
    const at = (i % STATED_PAGE) * QHEADER_LEN;
    return this.#pages[Math.floor(i / STATED_PAGE)].subarray(at, at + QHEADER_LEN);
  }
}
// What reading a stored file threw. A file that does not read back (its seal or its form is
// wrong: `qr_state_...`) is damaged for good. Anything else, a disk or system error above all
// (EIO, EMFILE, EBUSY, EACCES), may pass: it says nothing about what is stored.
const damaged = (e) => e instanceof Error && e.code === undefined && /^qr_state_/.test(e.message);
const retryName = (e) => (e && typeof e.code === 'string' ? e.code : String(e?.message ?? e)).slice(0, 80);
// How many verdicts each verifier's memo keeps.
export const VERIFY_MEMO = 4096;
// The most proofs one call checks ahead (QNode.proofsAhead): no more than a memo keeps, and
// what 16 blocks can hold (a fresh block has room for 139 proofs at most, QR-DESIGN section 24).
export const PROOFS_AHEAD_MOST = 4096;
// The most hashes one call makes ahead (QNode.hashesAhead): no more than the hash keeps.
export const HASHES_AHEAD_MOST = 2048;
// The most seats of one stretch of blocks whose hashes are made ahead (QNode.workAhead). A
// block's seats are under its header's work, but whether a seat shows its own work only its
// hash tells. This bounds what one stretch has hashed ahead: the seats of one block, or of
// blocks that seat this many.
export const SEATS_AHEAD_MOST = 256;

// The same verifier, remembering its verdict for the same public inputs and the same proof
// bytes: a transaction is proved once and checked by the mempool, a template and a block.
// Only a verdict is remembered: that the proof verifies, or that the verifier refused it
// (`refused`). A verifier that could not give one (it could not run, it timed out, the public
// inputs could not be written) is asked again the next time. When the memo is full the verdict
// used longest ago goes, one at a time. `kind` names the verifier inside the key, and the
// proof's length comes before its bytes, so no two different checks share a key. While
// `memo.off` is set a remembered verdict is not used and the verifier runs (QNode.verifyAnew).
//
// A proof checked ahead (QNode.proofsAhead) is not in the memo: its verdict waits in
// `memo.ahead`, by the same key, and is taken into the memo the first time the proof is asked
// for here, in place of a run of the verifier. Only a proof that verified waits there.
function memoKey(kind, proofWire, pub, proof) {
  const wire = proofWire(proof);
  if (!Buffer.isBuffer(wire)) throw new Error('qr_proof_wire');
  const length = Buffer.alloc(8);
  length.writeBigUInt64LE(BigInt(wire.length));
  const text = JSON.stringify(pub, (_, v) => (typeof v === 'bigint' ? `${v}n` : v));
  return createHash('sha256').update(`shear-quill verify memo v1 ${kind}\n`).update(length).update(wire).update(text).digest('hex');
}
function remember(verify, proofWire, kind, limit, memo) {
  if (typeof verify !== 'function') return verify;
  const seen = new Map();
  memo.seen[kind] = seen;
  const f = (pub, proof) => {
    // (`memo.unproven`: every rule but the proof is asked, QNode.unproven.)
    if (memo.unproven) return { ok: true };
    let key;
    try {
      key = memoKey(kind, proofWire, pub, proof);
    } catch {
      return verify(pub, proof);
    }
    const kept = memo.off ? undefined : seen.get(key);
    // (`memo.unkept`: a check that keeps nothing and leaves what is kept as it found it,
    // QNode.verifyAnew, QNode.unkept. `memo.trial`: what is kept is kept only if what the
    // check is for is taken, QNode.keeping.)
    if (kept !== undefined) {
      if (!memo.unkept) {
        seen.delete(key);
        seen.set(key, kept);
      }
      return kept ? { ok: true } : { ok: false, reason: 'refused' };
    }
    if (!memo.off && memo.ahead.has(key)) {
      if (memo.unkept) return { ok: true };
      const mine = memo.ahead.get(key);
      memo.ahead.delete(key);
      if (seen.size >= limit) seen.delete(seen.keys().next().value);
      seen.set(key, true);
      if (memo.trial) memo.trial.push(() => { if (seen.delete(key)) memo.ahead.set(key, mine); });
      return { ok: true };
    }
    // (`memo.told`: this proof was checked off this thread for the check that asks now, and that is
    // its verdict, QNode.withVerdict.)
    const v = memo.told !== null && memo.told.key === key ? { ...memo.told.verdict } : verify(pub, proof);
    if (!memo.unkept && v && (v.ok === true || (v.ok === false && v.reason === 'refused'))) {
      const had = seen.has(key);
      if (!had && seen.size >= limit) seen.delete(seen.keys().next().value);
      seen.set(key, v.ok === true);
      if (memo.trial && !had) memo.trial.push(() => seen.delete(key));
    }
    return v;
  };
  // The memo is the node's own; what it stands in front of keeps its mark.
  if (verify[CLEAR_WITNESS]) Object.defineProperty(f, CLEAR_WITNESS, { value: true });
  if (verify[REAL_VERIFIER] === true) Object.defineProperty(f, REAL_VERIFIER, { value: true });
  return f;
}

// The proof-of-work hash of a header is the dear part of every check of a header or a share,
// and it is the same whenever it is made. The node makes it once and keeps the last HASH_MEMO
// of them, by the header's bytes: a block that comes does not make it hash the shares it
// holds again, a chain it syncs is hashed when its headers are checked and not again when its
// blocks are applied, and a block told by its header first is hashed once. Only a whole hash
// is kept. While `memo.off` is set a kept hash is not used (QNode.verifyAnew), here or in the
// hash itself where that keeps hashes of its own (HASH_ANEW marks its way past them).
export const HASH_MEMO = 8192;
function hashOnce(shareHash, limit, memo) {
  if (typeof shareHash !== 'function') return shareHash;
  const anew = typeof shareHash[HASH_ANEW] === 'function' ? shareHash[HASH_ANEW] : shareHash;
  const seen = new Map();
  const f = (header) => {
    if (!Buffer.isBuffer(header)) return shareHash(header);
    const key = header.toString('latin1');
    const kept = memo.off ? undefined : seen.get(key);
    if (kept !== undefined) {
      if (!memo.unkept) {
        seen.delete(key);
        seen.set(key, kept);
      }
      return Buffer.from(kept);
    }
    // (A hash made earlier in the same taking that keeps nothing, QNode.unkept: not made
    // twice. Not where the hash is to be made anew.)
    const mine = memo.off || !memo.scratch ? undefined : memo.scratch.get(key);
    // (On trial the hash is kept here alone, where it can be dropped again.)
    const keeps = !memo.unkept && !memo.trial;
    // (A check that keeps nothing is hashed as what a peer sends is, anew: a stem passed on
    // and the node's own then cost the thread the same, the once-a-minute cover included.
    // The judging of a block, kept or on trial, is the timed plain hash, which makes none.)
    const hash = mine !== undefined ? Buffer.from(mine) : memo.off || memo.unkept ? anew(header, keeps) : shareHash(header, keeps, true);
    if (Buffer.isBuffer(hash) && memo.unkept && memo.scratch && !memo.off) memo.scratch.set(key, Buffer.from(hash));
    if (Buffer.isBuffer(hash) && !memo.unkept) {
      const had = seen.has(key);
      if (!had && seen.size >= limit) seen.delete(seen.keys().next().value);
      seen.delete(key);
      seen.set(key, Buffer.from(hash));
      if (memo.trial && !had) memo.trial.push(() => seen.delete(key));
    }
    return hash;
  };
  // The memo is the node's own; what it stands in front of keeps its marks. (HASH_AHEAD_DROP
  // among them, as it is: it drops only what was never asked for, and the node keeps a hash
  // only of what it asked for.)
  for (const mark of Object.getOwnPropertySymbols(shareHash)) if (mark !== HASH_AHEAD && mark !== HASH_AHEAD_LATER) Object.defineProperty(f, mark, { value: shareHash[mark] });
  // Its several-core way, where it has one: only headers the node keeps no hash of, and none
  // while a check is made anew, which is to cost what one hash at a time costs.
  const ahead = shareHash[HASH_AHEAD];
  if (typeof ahead === 'function') {
    Object.defineProperty(f, HASH_AHEAD, {
      value: (headers) => {
        if (memo.off) return 0;
        const need = headers.filter((h) => Buffer.isBuffer(h) && !seen.has(h.toString('latin1')));
        return need.length < 2 ? 0 : ahead(need);
      },
    });
  }
  // The same off the node's thread, where the hash has that way (QNode.hashesAhead): a promise
  // of how many were made, with stop().
  const later = shareHash[HASH_AHEAD_LATER];
  if (typeof later === 'function') {
    Object.defineProperty(f, HASH_AHEAD_LATER, {
      value: (headers, threads) => {
        const need = memo.off ? [] : headers.filter((h) => Buffer.isBuffer(h) && !seen.has(h.toString('latin1')));
        if (need.length === 0) return Object.assign(Promise.resolve(0), { stop: () => {} });
        return later(need, threads);
      },
    });
  }
  return f;
}

// The template and the coinbase are under the header's body root, and the template counts no
// more bytes than a fresh block may: null, or the reason.
function underHeader(h, coinbase, t) {
  if (t === null || typeof t !== 'object' || Object.hasOwn(t, 'coinbase')) return 'malformed:share';
  if (!bodyRootFrom({ ...t, coinbase: coinbaseDigest(decodeCoinbase(encodeCoinbase(coinbase))) }).equals(h.bodyRoot)) return 'share_coinbase';
  if (t.bytes > BigInt(MAX_FRESH_BLOCK_BYTES)) return 'block_bytes';
  return null;
}


// Are a block's seats (R163, SY-15 A) the ones its template's seat root is of, by their ids
// alone? null, or the reason it is refused for. Whether each seat holds is the share DAG's to
// say when the block is applied (share_dag.js checkSeats).
function seatsNamed(seats, root) {
  if (!Array.isArray(seats) || seats.length > MAX_BLOCK_SHARES) return Array.isArray(seats) ? 'seat_count' : 'malformed:seats';
  let ids;
  try {
    ids = seats.map((s) => headerId(s?.header));
  } catch (e) {
    return `malformed:${e.message}`;
  }
  return Buffer.isBuffer(root) && seatRoot(ids).equals(root) ? null : 'seat_root';
}

// A refusal whose reason can also name a fault of this node, not of the block: anything
// thrown while a block is judged is called `malformed:` (of the block or of a seat), public
// inputs that could not be written, a verifier this node does not have. A verdict is kept
// against a block by its id only for a reason that is not one of these.
const mayBeOwnFault = (reason) => typeof reason !== 'string' || /(^|:)malformed:|:(no_verifier|public_inputs)$/.test(reason);

export class QNode {
  // The runs of headers this node checked itself.
  #runs;

  // The lists of headers whose work is stated and not all shown (stateHeaders).
  #stated = new WeakSet();

  // Whether the verifiers' memos and the kept hashes are passed over (verifyAnew).
  // `ahead`: the verdicts of proofs checked ahead that no check has asked for yet (proofsAhead).
  #memo = { off: false, unkept: false, trial: null, scratch: null, told: null, unproven: false, seen: {}, ahead: new Map() };

  // The program that checks one proof off the node's thread, or null (the constructor's `proofLater`).
  #laterBy = null;

  // The program that checks proofs ahead, or null (the constructor's `proofsAhead`).
  #aheadBy = null;

  // The most threads the hashes of a sync are made on, off the node's own (`aheadThreads`).
  #aheadThreads = 1;

  // The supply audit's replay (supply.js), a ledger, share DAG and payout of its own: kept from
  // one supplyAudit call to the next only while it is stopped short of the tip, and let go once
  // it is done. Then the node keeps the result alone, with the tip it was made at.
  #supply = null;
  #supplyDone = null;

  // book: the network's book id. genesis: { id, bits, timeMs } of its genesis header.
  // reserve: the network's Reserve settings. verifiers: the proof verifiers the ledger takes
  // (verifySpend, verifyLock, verifyBatch, verifyClaim, verifyReserve). proofBytes(proof) and
  // proofWire(proof): a proof's wire length and wire bytes, from the same verifier.
  // shareHash(header): the proof of work (ShearHash). now(): the node's clock, Unix ms.
  // verifyMemo: how many verdicts each verifier's memo keeps.
  // store: where the chain is kept (store.js): a DiskStore's folder, or memory by default. A
  // node opened on a store that holds a chain is the node that wrote it. proofFromWire(bytes):
  // a proof back from its wire bytes, to read a stored body's transactions.
  // minPrunedWork: the least work a chain's headers must show before this node takes a body
  // of it without its proofs (syncChain). A node of a network must be given one above zero: a
  // figure from the chain it means to follow. Only the developer network may go without.
  // keepProofs: true for a node that never drops a proof by itself (#pruneSome): a pool's own
  // node, whose public supply figures are checked from every proof of its chain. (Not in the
  // node's own release, v11.3.1: the pool's copy of this file has it, pool/NODE-FILES.md. A
  // node that does not ask prunes as the release does.)
  // checkpoint: a block of the chain this node means to follow, pinned (params.js
  // pinnedCheckpoint): { height, id, work }, or null. The node follows no chain with another
  // block at that height: it syncs no such headers (header_checkpoint), takes no such block on
  // its tip or off it (block_checkpoint), holds no block off its tip at or below that height once
  // its own chain holds the pin (block_checkpoint: that branch can never hold it), syncs no chain
  // from genesis in place of its own that would leave it (reorg_checkpoint), and reopens a stored
  // chain only up to another block at that height. Security audit #2.
  // proofsAhead(items): a way to check many proofs at once off the node's one thread, or null:
  // items are { kind, pub, proof } (kind: 'spend', 'lock', 'batch' or 'claim'; pub and proof as
  // the verifier of that kind takes them), and it resolves to how many of the first of them
  // verified, by the same rule as the verifiers; the promise may have stop(). A node that is
  // given one does the dear work of a sync ahead of its checks and off its one thread: the
  // proofs (workAhead) and, where the proof-of-work hash has a way for it (HASH_AHEAD_LATER),
  // the hashes (hashesAhead, workAhead), on `aheadThreads` threads at most.
  // proofLater(item): a way to check one proof off the node's one thread, or null: item as those of
  // proofsAhead, and it resolves to the verdict the verifier of that kind gives ({ ok, reason }).
  // What is handed in on a link is checked with it (QPeers.submitTxLater).
  // genesisPay: the start-payment code of a network that opens with an allocation, or
  // genesisNote: the commitment of that opening note, as a pinned genesis holds it (params.js
  // pinnedGenesis). One or the other, never both; with either, genesis.id must be the header
  // the note makes. With neither the ledger opens empty.
  constructor({
    book, genesis, reserve, verifiers = {}, proofBytes, proofWire = (p) => p, proofFromWire = (p) => p, shareHash, now = () => BigInt(Date.now()), mempoolBytes,
    verifyMemo = VERIFY_MEMO, store = new MemoryStore(), sideBytes = SIDE_MAX_BYTES, minPrunedWork = 0n, checkpoint = null, name = null, genesisPay = null, genesisNote: pinnedNote = null,
    proofsAhead = null, proofLater = null, aheadThreads = 1, keepProofs = false, ...other
  } = {}) {
    if (typeof minPrunedWork !== 'bigint' || minPrunedWork < 0n) throw new Error('qr_node');
    if (typeof keepProofs !== 'boolean') throw new Error('qr_node');
    if (checkpoint !== null) {
      const keys = checkpoint && typeof checkpoint === 'object' ? Object.keys(checkpoint).sort().join(',') : '';
      if (keys !== 'height,id,work' || !Number.isSafeInteger(checkpoint.height) || checkpoint.height < 1 || !Buffer.isBuffer(checkpoint.id) || checkpoint.id.length !== 48 || typeof checkpoint.work !== 'bigint' || checkpoint.work < 1n) throw new Error('qr_node');
    }
    if (!Number.isSafeInteger(sideBytes) || sideBytes < 1) throw new Error('qr_node');
    if (Object.keys(other).length > 0 || typeof now !== 'function' || typeof proofWire !== 'function' || typeof proofFromWire !== 'function') throw new Error('qr_node');
    if (store === null || typeof store !== 'object' || typeof store.putBlock !== 'function') throw new Error('qr_node');
    if (!Number.isSafeInteger(verifyMemo) || verifyMemo < 1) throw new Error('qr_node');
    if (proofsAhead !== null && typeof proofsAhead !== 'function') throw new Error('qr_node');
    if (proofLater !== null && typeof proofLater !== 'function') throw new Error('qr_node');
    if (!Number.isSafeInteger(aheadThreads) || aheadThreads < 1 || aheadThreads > 64) throw new Error('qr_node');
    const { verifySpend, verifyLock, verifyBatch, verifyClaim, verifyReserve, ...unknown } = verifiers;
    if (Object.keys(unknown).length > 0) throw new Error('qr_node');
    if (name !== null && (typeof name !== 'string' || name.length === 0)) throw new Error('qr_node');
    // The network this node is of, as the supply audit replays it (supply.js): its name, book and
    // genesis, and the settings its ledger, share DAG and payout are built with. The verifiers
    // are the bare ones: a replay checks every proof again.
    const kept = (v, kind) => remember(v, proofWire, kind, verifyMemo, this.#memo);
    let genesisNote = null;
    if (genesisPay !== null) {
      if (pinnedNote !== null || typeof genesisPay !== 'string' || typeof name !== 'string' || typeof genesis?.timeMs !== 'bigint' || typeof genesis?.bits !== 'number') throw new Error('qr_node');
      const date = new Date(Number(genesis.timeMs)).toISOString().replace(/\.\d{3}Z$/, 'Z');
      const spec = { name, genesis: date, genesisBits: genesis.bits, genesisPay };
      const header = genesisHeader(spec);
      if (!Buffer.isBuffer(genesis.id) || !headerId(header).equals(genesis.id)) throw new Error('qr_node_genesis');
      // (A network with no allocation has no note: its ledger opens empty.)
      genesisNote = genesisAllocation(spec)?.cm ?? null;
    } else if (pinnedNote !== null) {
      if (!Buffer.isBuffer(pinnedNote) || pinnedNote.length !== 48 || typeof name !== 'string' || typeof genesis?.timeMs !== 'bigint' || typeof genesis?.bits !== 'number') throw new Error('qr_node');
      // Only a network that opens with an allocation has an opening note.
      if (genesisAllocRho(name) === 0n) throw new Error('qr_node');
      if (!Buffer.isBuffer(genesis.id) || !headerId(genesisHeaderOf({ timeMs: genesis.timeMs, bits: genesis.bits, note: pinnedNote })).equals(genesis.id)) throw new Error('qr_node_genesis');
      genesisNote = Buffer.from(pinnedNote);
    } else if (opensEmpty(name)) {
      // A network that opens with no allocation (mainnet): its genesis is the header of its
      // time and bits over an empty ledger, and a node of it checks that it is.
      if (typeof genesis?.timeMs !== 'bigint' || typeof genesis?.bits !== 'number') throw new Error('qr_node');
      if (!Buffer.isBuffer(genesis.id) || !headerId(genesisHeaderOf({ timeMs: genesis.timeMs, bits: genesis.bits, note: null })).equals(genesis.id)) throw new Error('qr_node_genesis');
    }
    this.network = Object.freeze({
      name, book, genesis, reserve, verifiers: { verifySpend, verifyLock, verifyBatch, verifyClaim, verifyReserve }, proofBytes, proofWire, proofFromWire, shareHash, genesisPay,
      genesisNote: genesisNote === null ? null : Buffer.from(genesisNote),
    });
    this.ledger = new QLedger({
      verifySpend: kept(verifySpend, 'spend'), verifyLock: kept(verifyLock, 'lock'), verifyBatch: kept(verifyBatch, 'batch'), verifyClaim: kept(verifyClaim, 'claim'),
      verifyReserve: kept(verifyReserve, 'reserve'),
      proofBytes, book, reserve, genesisNote,
    });
    // Proofs are checked ahead by the real verifier alone on every network but the developer
    // network's, as the ledger's own verifiers are (ledger.js).
    if (proofsAhead !== null && !this.ledger.book.equals(QR_REGTEST_BOOK) && proofsAhead[REAL_VERIFIER] !== true) throw new Error('qr_node_verifier');
    if (proofLater !== null && !this.ledger.book.equals(QR_REGTEST_BOOK) && proofLater[REAL_VERIFIER] !== true) throw new Error('qr_node_verifier');
    this.#aheadBy = proofsAhead;
    this.#laterBy = proofLater;
    this.#aheadThreads = aheadThreads;
    this.dag = new ShareDag({ book, genesis, shareHash: hashOnce(shareHash, HASH_MEMO, this.#memo), bitsRule: bitsRuleOf(genesis), now });
    this.payout = new QPayout({ ledger: this.ledger, dag: this.dag, proofWire });
    // The mempool pins the part of what the tip named that the child can hold, until the child
    // is built (C-1003; ME P2-1): the payout's list.
    const named = () => this.payout.next;
    // (When something came into the open here is read on this node's clock: shown.js.)
    const openClock = () => Number(now());
    this.mempool = new QMempool({ ledger: this.ledger, named, now: openClock, ...(mempoolBytes === undefined ? {} : { maxBytes: mempoolBytes }) });
    // The shares this node has seen that its next block can commit.
    this.shares = new SharePool({ dag: this.dag, now: openClock });
    this.proofWire = proofWire;
    this.proofFromWire = proofFromWire;
    this.now = now;
    // The blocks of the chain, by height, and snapshots of the state: what a node serves and
    // what it comes back from.
    this.store = store;
    // How many stored blocks stood above the newest snapshot when the node was opened, and
    // were checked and applied again.
    this.replayed = 0;
    // Why the node stopped, or null. A node stops when its own state after a block is not
    // what the block's header committed to: a fault in these rules, and nothing may be built
    // on it. A stopped node takes no block and no transaction and gives no template.
    this.halted = null;
    // Why the pruning job last stopped short (a store that could not read or write a body), or null.
    this.pruneFault = null;
    this.keepProofs = keepProofs;
    // The work of the chain: the sum of every block's work (blockWork of its bits) up to the
    // tip. A node follows the chain with the most.
    this.work = 0n;
    this.genesis = { ...this.dag.tip, work: 0n, dagRoot: this.dag.root };
    if (minPrunedWork === 0n && !this.ledger.book.equals(QR_REGTEST_BOOK)) throw new Error('qr_node_pruned_work');
    this.minPrunedWork = minPrunedWork;
    this.checkpoint = checkpoint === null ? null : Object.freeze({ height: checkpoint.height, id: Buffer.from(checkpoint.id), work: checkpoint.work });
    // The most work this node has seen done in one chain of headers, each checked: its own
    // chain, a held branch, or headers given for a sync. Kept in memory only.
    this.bestWork = 0n;
    // The chain's blocks a node may go back to, id to height: the tip and the 1,000 below it.
    this.index = new Map([[hex(this.genesis.id), 0]]);
    // Blocks that are not on the chain, by id: each stands on a block of the chain or on
    // another of these, its header's work is done at the bits its parent gives, and every part
    // of it is the one its header names (#named). Whether it is valid is not checked until its
    // branch outweighs the chain. Kept in memory only.
    this.side = new Map();
    this.sideBytes = 0;
    this.sideMaxBytes = sideBytes;
    // Blocks whose branch was tried and that did not hold.
    this.bad = new Set();
    this.#runs = new WeakSet();
    // The state of a node that has taken no block, to go back to.
    this.fresh = encodeState(this.dumpState());
    // A node that does not come up holds no folder: whoever opens it next is not shut out.
    try {
      store.open({ book: this.ledger.book, genesis: { id: this.dag.tip.id, bits: genesis.bits, timeMs: genesis.timeMs } });
      this.#reopen();
    } catch (e) {
      try {
        store.close?.();
      } catch {
        // The first fault is the one to report.
      }
      throw e;
    }
    // A node that opens with blocks already 1,000 below its tip and still whole starts on them.
    this.#pruneSome();
  }

  // The whole state a block can change: ledger, share DAG and payout, as plain values
  // (state_codec.js). Two nodes that took the same blocks give the same bytes.
  dumpState() {
    return { ledger: this.ledger.dump(), dag: this.dag.dump(), payout: this.payout.dump() };
  }

  #loadState(dump) {
    this.ledger.load(dump.ledger);
    this.dag.load(dump.dag);
    this.payout.load(dump.payout);
  }

  // A block as it came on the wire, from the two parts a node keeps of it. Without a body:
  // the block's share part alone.
  #whole(head, body) {
    const block = { header: head.header, coinbase: decodeCoinbase(head.coinbase), template: head.template, shares: head.shares, seats: head.seats, next: head.next };
    return body === null ? block : { ...block, txs: blockTxs(body, this.proofFromWire) };
  }

  // Come back from the store: the newest snapshot that reads back and is of a stored block,
  // then every stored block above it, checked and applied as when it first came. A block that
  // does not read back, or is refused, ends the chain before it.
  #reopen() {
    // A stored chain with another block at the pinned height is kept only below it; the node
    // goes on from there as from any stored block that is refused.
    const pin = this.checkpoint;
    if (pin !== null && this.store.height() >= pin.height && !this.store.head(pin.height).id.equals(pin.id)) {
      for (const h of this.store.states()) if (h >= pin.height) this.store.dropState(h);
      this.store.dropFrom(pin.height);
    }
    const top = this.store.height();
    for (const height of this.store.states()) {
      if (height > top) {
        this.store.dropState(height);
        continue;
      }
      try {
        this.#loadSnapshot(height);
        break;
      } catch (e) {
        // A snapshot the disk could not give now is not given up: the node does not open.
        // (One that reads but is not this block's state can be made again, and goes.)
        if (typeof e?.code === 'string') throw new Error(`qr_node_retry:${retryName(e)}`);
        // Not a snapshot of this chain's block at that height: passed over, and removed.
        this.store.dropState(height);
        this.#loadFresh();
      }
    }
    for (let height = this.height + 1; height <= top; height++) {
      let applied;
      try {
        applied = this.#replay(height);
      } catch (e) {
        // Only a stored block that does not read back ends the chain before it. A disk that
        // failed for a moment, or anything else thrown here, is no reason to delete a block:
        // the node does not open, and may be opened again.
        if (!damaged(e)) throw new Error(`qr_node_retry:${retryName(e)}`);
        applied = { ok: false };
      }
      if (this.halted) throw new Error(`qr_node_reopen:${this.halted}`);
      // A stored block was in time when it was taken. If it is ahead now, this node's clock
      // is wrong, and nothing of the chain is given up for that.
      if (!applied.ok && /_time_ahead$/.test(applied.reason ?? '')) throw new Error('qr_node_clock');
      // Nor when the node could not check the block at all: it does not open, and may be
      // opened again.
      if (!applied.ok && noVerdict(applied.reason)) throw new Error(`qr_node_retry:${applied.reason}`);
      if (!applied.ok) {
        this.store.dropFrom(height);
        break;
      }
      this.replayed += 1;
      this.#snapshot();
    }
    const tip = this.height;
    for (let h = Math.max(1, tip - REORG_MAX_DEPTH); h <= tip; h++) this.index.set(hex(this.store.head(h).id), h);
    if (tip > REORG_MAX_DEPTH) this.index.delete(hex(this.genesis.id));
  }

  #loadFresh() {
    this.#loadState(decodeState(this.fresh));
    this.work = 0n;
  }

  // The state as it stood after the stored block at `height`, from the snapshot of it. Throws
  // when there is none that reads back and is of that block.
  #loadSnapshot(height) {
    const snap = this.store.state(height);
    const head = this.store.head(height);
    if (snap === null || typeof snap !== 'object' || snap.height !== height || !Buffer.isBuffer(snap.id) || !snap.id.equals(head.id)) throw new Error('qr_store_state');
    // The work up to that block is the block's own record of it.
    if (typeof snap.work !== 'bigint' || snap.work !== head.work) throw new Error('qr_store_state');
    this.#loadState(snap.state);
    this.work = snap.work;
    if (this.ledger.height !== height || !this.dag.tip.id.equals(snap.id)) throw new Error('qr_store_state');
    // The state is the one that block's header commits to: the ledger's roots and counts and
    // the share DAG's root, against the stored block's template. (A snapshot's seal says the
    // file is whole, not that its state is the chain's.)
    const { template } = head;
    const now = this.ledger.state();
    if (Object.keys(now).some((k) => (Buffer.isBuffer(now[k]) ? !now[k].equals(template[k]) : now[k] !== template[k])) || !this.dag.root.equals(template.dagRoot)) throw new Error('qr_store_state');
  }

  // The stored block at `height`, checked and applied again on the state below it.
  // A stored body that has dropped its proofs is applied as it is, with the size the node
  // recorded for it: the node checked it, or took it under 1,000 blocks of work, before.
  #replay(height) {
    const head = this.store.head(height);
    const body = this.store.body(height);
    const applied = body.proofRoot === undefined ? this.#apply(this.#whole(head, body)) : this.#applyPruned(this.#whole(head, null), body);
    if (!applied.ok) return applied;
    this.work += blockWork(this.tip.bits);
    return applied.id.equals(head.id) && head.work === this.work ? applied : { ok: false, reason: 'qr_store_block' };
  }

  // Write a snapshot when one is due, and drop the snapshots the store's policy no longer
  // keeps.
  #snapshot() {
    const { snapshotEvery, keepRecent, sparseEvery } = this.store;
    const height = this.height;
    if (height % snapshotEvery !== 0) return;
    this.store.putState(height, { height, id: this.dag.tip.id, work: this.work, state: this.dumpState() });
    for (const h of this.store.states()) {
      const recent = h > height - keepRecent * snapshotEvery;
      const sparse = h % sparseEvery === 0 && h >= height - PROOF_PRUNE_DEPTH - sparseEvery;
      if (!recent && !sparse) this.store.dropState(h);
    }
  }

  get height() {
    return this.ledger.height;
  }

  // Give the store up (a folder has one writer at a time).
  close() {
    this.store.close();
  }

  get tip() {
    return this.dag.tip;
  }

  // Take a transaction into the mempool: { ok } or { ok: false, reason }.
  submitTx(tx) {
    if (this.halted) return { ok: false, reason: 'node_halted' };
    return this.mempool.add(tx);
  }

  // Take a share into the share pool: { ok: true, id } or { ok: false, reason }.
  submitShare(share) {
    if (this.halted) return { ok: false, reason: 'node_halted' };
    return this.shares.add(share);
  }

  // What submitShare would say of a share before its hash is made, at no cost worth
  // counting: { ok: false, reason } when it is refused without the hash, { ok: true } when
  // only the hash is left. Nothing is changed. sees: as one asker may be answered
  // (SharePool.before).
  shareBefore(share, sees = null) {
    if (this.halted) return { ok: false, reason: 'node_halted' };
    return this.shares.before(share, sees);
  }

  // What a miner builds on at `timeMs`: a part of the transactions the tip named for the next
  // block (R163, Owner rulings SY-12 A and SY-27 A), as QMempool.named takes it within `limit`
  // bytes (the median unless told otherwise); the mempool's transactions for the block after
  // it, in the canonical order, within `limit` bytes, the list cut to the room its digests
  // leave in this block (`next`, their digests; C-1003, PROT F2 and F3: an honest block never
  // goes over the room for its list); the shares the tip seated, as many as the block's window
  // holds (R163, Owner ruling SY-15 A: `shares`, which it must commit); the seats it names for
  // the block after it (`seats`: the share pool's, unless given); the template its header
  // commits to; and the target. The room is split list first (ME P3-1, builder policy): 48
  // bytes are set aside for each transaction the child could take beside what this block would
  // hold, and the transactions due now fill what is left, so they never starve the list.
  // openBy (ms, on this node's clock): what waits here is used only if it is in the open since
  // then or before (a copy replaced since then in place of its replacement), for a job given to
  // another machine; not given, for the
  // node's own mining, all of it is used at once.
  // { ok: true, txs, next, shares, seats, template, bits } or { ok: false, reason, index }.
  candidate(options = {}) {
    const { timeMs, seats, limit, coinbase = null, openBy = Infinity, ...unknown } = options;
    // An option this does not know is a caller's fault, told, never passed over.
    const odd = Object.keys(unknown);
    if (odd.length) throw new Error(`qr_candidate_option:${odd.join(',')}`);
    if (this.halted) return { ok: false, reason: 'node_halted', index: -1 };
    // Never past the ledger's limit, the list's digests included, whatever is asked for.
    const room = Math.min(limit ?? sizeMedian(this.ledger.sizes), this.ledger.blockBytesLimit());
    // The list's room first (ME P3-1): a digest for each transaction the child could take
    // beside what this block would hold; then the transactions due now, within what is left.
    // The mempool pins exactly what this takes (QMempool.childHolds; ME round 8 P3-1).
    const list = this.nextList();
    const txs = this.mempool.childHolds(list, room, openBy);
    const most = Math.max(0, Math.floor((room - blockBytes(txs, this.ledger.proofBytes)) / NEXT_DIGEST_BYTES));
    const next = this.mempool.select(room, txs, openBy).slice(0, most).map((tx) => itemDigest(tx, this.ledger.book));
    const bits = this.dag.bitsRule(this.dag.tip, timeMs);
    const committed = bits === null ? [] : this.seatList().slice(0, this.dag.seatsOwed(bits).length);
    // The next block's target follows from this block alone (its height and time; difficulty.js
    // bitsAfter): asked at the earliest time the next block may have, which gives the same.
    // The seats are what that block's window holds as well (Pool Share Auditor round 7 P3-1).
    const nextBits = bits === null ? null : this.dag.bitsRule({ height: this.dag.tip.height + 1, bits, timeMs }, timeMs + 1n);
    const named = seats ?? (bits === null ? [] : this.shares.selectSeats(bits, committed, coinbase, nextBits ?? bits, openBy));
    const made = this.payout.candidate(txs, committed, timeMs, next, named, coinbase);
    return made.ok ? { ...made, txs, next, shares: committed, seats: named } : made;
  }

  // The shares the tip seated for the next block, whole, in ascending order of id (none at
  // genesis): the block carries them, so a node that holds the tip holds them.
  seatList() {
    return this.height === 0 ? [] : this.store.head(this.height).seats;
  }

  // The digests of the transactions the tip named for the next block, in their order: the
  // list its template's next-body root is of (none at genesis).
  nextList() {
    return this.height === 0 ? [] : this.store.head(this.height).next;
  }

  // Take a block: { header, coinbase, template, shares, seats, txs, next }, whole (every proof and
  // every ciphertext), with the digests of the transactions it names for the block after it
  // (`next`, R163: the list its template's next-body root is of). A refused block changes
  // nothing: { ok: false, reason, index }.
  // On the tip: the payout's result. The cheap checks come first: its lists, its clock, its
  // header (the work too), then every part against that header (#readAs, the body too). Only
  // then is it judged, in the payout: its shares, its seats, its body, its proofs.
  // On another block the node knows: the block is held ({ ok: true, side: true, id }) once its
  // header's work is done; when its branch has more work than the chain, the node goes over to
  // it and the result of the branch's last block comes back with `reorg`: { fork, left, taken,
  // returned } (the height both chains share, the blocks left and taken, and how many
  // transactions of the blocks left are back in the mempool).
  acceptBlock(block) {
    const fail = (reason) => ({ ok: false, reason, index: -1 });
    if (this.halted) return fail('node_halted');
    const parts = ['header', 'coinbase', 'template', 'shares', 'seats', 'txs', 'next'];
    if (block === null || typeof block !== 'object' || Object.keys(block).length !== parts.length || !parts.every((k) => Object.hasOwn(block, k)) || !Array.isArray(block.txs)) return fail('malformed:block');
    let h;
    let coinbase;
    try {
      h = decodeHeader(block.header);
      coinbase = encodeCoinbase(block.coinbase);
    } catch (e) {
      return fail(`malformed:${e.message}`);
    }
    const listed = nextListFault(block);
    if (listed) return fail(listed);
    if (h.timeMs > this.now() + HEADER_AHEAD_MS) return fail('block_time_ahead');
    if (!h.prev.equals(this.tip.id)) return this.#offTip(block, h, coinbase);
    if (this.#leavesPin(this.height + 1, headerId(block.header))) return fail('block_checkpoint');
    // The tip's seats, whole: what this block does not commit of them goes back to the pool.
    const seated = this.seatList();
    // The seats given are the ones the template names, by their ids, before one of them is
    // hashed: a list that is not is no part of this block, and costs the node nothing.
    const unnamed = seatsNamed(block.seats, block.template?.seatRoot);
    if (unnamed !== null) return fail(unnamed);
    // A block this node refused before, given again as what its header names, is refused
    // for the same reason and not judged again; one it refuses now is remembered
    // (#refusedAhead), as in a sync.
    const id = headerId(block.header);
    const onto = this.tip.id;
    let read = null;
    const reading = (deep) => {
      if (read === null || (deep && !read.deep)) read = this.#readAs(block, block.header, () => this.#known(onto), false, block.txs, deep);
      return read;
    };
    // (Held to its header before it is judged, as in a sync: syncChain. The header's own
    // work first, as ever: nothing of a body is read under a header that shows none.)
    const head = this.checkHeader(block.header);
    if (!head.ok && head.reason !== 'block_known_bad') return fail(head.reason);
    const held = reading(true);
    if (!held.bound && held.why !== null) return fail(held.why);
    if (this.#noAhead.has(hex(id))) {
      const reason = this.#remembered(id, reading);
      if (reason !== null) return fail(reason);
    }
    const applied = this.#apply(block);
    if (!applied.ok && !this.halted) this.#remember(id, reading, applied.reason, this.payout.refusedAt === 'dag', true, { stage: this.payout.dag.stage, index: applied.index });
    if (!applied.ok || this.halted) return applied;
    try {
      this.work += blockWork(h.bits);
      const body = blockBody(block.txs, this.proofWire);
      // The store keeps its own copy, byte for byte: nothing of the caller's block is shared.
      this.store.putBlock(this.height, { id: applied.id, header: block.header, coinbase, template: block.template, shares: block.shares, seats: block.seats, next: block.next, work: this.work, credits: creditsOf(applied) }, body);
      this.#snapshot();
      this.index.set(hex(applied.id), this.height);
      while (this.index.size > REORG_MAX_DEPTH + 1) this.index.delete(this.index.keys().next().value);
      this.#trimSide();
      this.mempool.afterBlock();
      this.shares.refresh();
      this.#seatsBack(seated, [block]);
    } catch (e) {
      this.halted = `qr_node_store:${e.message}`;
      return fail('node_halted');
    }
    this.#pruneSome(1);
    return applied;
  }

  // Run `fn` with every proof it meets verified anew, whatever verdict is remembered for it.
  // For a check whose cost must not tell whether this node has seen the proof before: a stem
  // copy of a transaction the node holds on its stem (peer.js).
  // `keep` false: nor is anything it makes kept, no verdict and no hash. For the check of
  // what stays on the stem: a block is judged with what is kept, and what a node kept from
  // a stem would be its alone. What it takes in the open it checks and keeps as every node
  // does.
  verifyAnew(fn, keep = true) {
    const was = { off: this.#memo.off, unkept: this.#memo.unkept };
    this.#memo.off = true;
    // (Inside a check that keeps nothing, nothing is kept.)
    this.#memo.unkept = was.unkept || keep !== true;
    try {
      return fn();
    } finally {
      this.#memo.off = was.off;
      this.#memo.unkept = was.unkept;
    }
  }

  // Run `fn` with nothing it makes kept (no verdict, no hash), what is kept being used as
  // it is. For the first check of this node's own send or share, which then stays on its
  // stem: a block is judged with what is kept, and what a node kept of its own would be its
  // alone.
  // A hash made inside is used for the whole of `fn` (a pool hashes a rig's share, then
  // hands it in), and is gone with it.
  unkept(fn) {
    const was = this.#memo.unkept;
    const outer = this.#memo.scratch === null;
    this.#memo.unkept = true;
    if (outer) this.#memo.scratch = new Map();
    try {
      return fn();
    } finally {
      this.#memo.unkept = was;
      if (outer) this.#memo.scratch = null;
    }
  }

  // Run `fn` with what it makes kept, also inside a check that keeps nothing: for what is
  // taken into the open there, which every node checks and keeps. It is kept only if it is
  // taken (`taken(result)`): of what was not, nothing stays (a send the mempool had no room
  // for is told to no one, and is no more in the open than it was).
  keeping(fn, taken = () => true) {
    const was = { unkept: this.#memo.unkept, trial: this.#memo.trial };
    const trial = [];
    this.#memo.unkept = false;
    this.#memo.trial = trial;
    let ok = false;
    try {
      const r = fn();
      ok = taken(r) === true;
      return r;
    } finally {
      this.#memo.unkept = was.unkept;
      this.#memo.trial = was.trial;
      if (!ok) for (const undo of trial.reverse()) undo();
      else if (was.trial) was.trial.push(...trial);
    }
  }

  // Check the proof of a transaction off the node's thread (the constructor's `proofLater`): null
  // where the node has no way to, or a promise, which never rejects, of what withVerdict takes. The
  // public inputs are those of the chain as it stands now (QLedger.proofCheck).
  proofLater(tx) {
    if (this.#laterBy === null) return null;
    const failed = { key: null, verdict: { ok: false, reason: 'verifier_error' } };
    const check = this.ledger.proofCheck(tx);
    if (check === null) return Promise.resolve(failed);
    let key;
    let pending;
    try {
      key = memoKey(check.kind, this.proofWire, check.pub, check.proof);
      pending = this.#laterBy(check);
    } catch {
      return Promise.resolve(failed);
    }
    const read = (v) => ({ key, verdict: v?.ok === true ? { ok: true } : { ok: false, reason: typeof v?.reason === 'string' ? v.reason : 'verifier_error' } });
    return Promise.resolve(pending).then(read, () => failed);
  }

  get checksLater() {
    return this.#laterBy !== null;
  }

  // What the rules say of a transaction when its proof is left out: `fn` is a check of it and takes
  // nothing. A refusal is one no proof could change; { ok: true } says that the proof is what is left
  // to check, and nothing more.
  unproven(fn) {
    const was = this.#memo.unproven;
    this.#memo.unproven = true;
    try {
      return fn();
    } finally {
      this.#memo.unproven = was;
    }
  }

  // How many such checks may run at once now (2 at the most): each is a process with memory of its
  // own (binius.js `later.room`). (A pool's memory sum counts on that 2: pool/src/shear_boot.js
  // POOL_VERIFIERS_AT_ONCE. A change here is a change there.)
  checksAtOnce() {
    return this.#laterBy?.room?.() === false ? 1 : 2;
  }

  // Run `fn`, a check of that one transaction, with the verdict proofLater gave for its proof in
  // place of a run of the verifier: for exactly those proof bytes and public inputs. Any other
  // proof, or that one with public inputs the chain has changed meanwhile, is checked as ever.
  withVerdict(told, fn) {
    const was = this.#memo.told;
    this.#memo.told = told;
    try {
      return fn();
    } finally {
      this.#memo.told = was;
    }
  }

  // Does this node check proofs ahead (the constructor's `proofsAhead`)?
  get checksAhead() {
    return this.#aheadBy !== null;
  }

  // Make ahead the proof-of-work hashes of headers, off the node's one thread, so that the
  // checks that need them (checkHeaders, a block's seats) read them at no cost: headers are
  // hashed in batches, on the hash's own threads, and the node keeps serving its wallets and
  // peers while it checks. Gives { ready, drop() }: `ready` resolves
  // when the hashes are made (it never rejects); drop() gives up what is not made yet and
  // lets go of every hash made here that no check asked for (HASH_AHEAD_DROP; those on their
  // way when it is called, as soon as they are made), so the node
  // keeps a hash only of a header it checked, as it does without this. It decides nothing: a
  // check reads a hash from the hash itself. Where the hash has no such way nothing is made.
  // onTurn: called when the work begins (it waits its turn behind other work ahead, #turn).
  // onto: where the headers are said to go (a height of this node's chain, or a run it
  // checked), for a run of block headers: only those that join it are hashed (#joined). Or the
  // stated headers they are of (stateHeaders, unshown): those were seen to join already.
  hashesAhead(headers, onto, onTurn) {
    const later = this.dag.shareHash?.[HASH_AHEAD_LATER];
    const none = { ready: Promise.resolve(), drop: () => {} };
    // (Nothing while a check is made anew: it is to cost what one hash at a time costs.)
    if (this.#aheadBy === null || this.#memo.off || typeof later !== 'function' || !Array.isArray(headers) || headers.length === 0) return none;
    let list = headers.filter((h) => Buffer.isBuffer(h)).slice(0, HASHES_AHEAD_MOST);
    if (onto !== undefined && !this.#stated.has(onto)) {
      list = list.slice(0, this.#joined(list, onto));
      // (And not this node's own blocks among them, which checkHeaders does not hash.)
      const first = (onto instanceof HeaderRun ? onto.tip.height : onto) + 1;
      list = list.filter((h, i) => !this.#own(first + i, h));
    }
    if (list.length === 0) return none;
    let pending = null;
    let made = false;
    let dropped = false;
    // These headers are waited for by this piece of work until it is let go: another piece
    // that waits for the same ones (a second peer's answer with the same headers, whose turn
    // found them made) keeps them when this one is let go.
    const wants = this.#aheadWants;
    const keys = list.map((h) => h.toString('latin1'));
    // (n: how many wait; begun: one of them had its turn, so the hash may have been made.)
    for (const key of keys) {
      const want = wants.get(key) ?? { n: 0, begun: false };
      want.n += 1;
      wants.set(key, want);
    }
    let held = true;
    // (`keep`: the hashes made stay where the hash keeps them, its own bound their only one:
    // for a run given up for another, peer.js #lead, whose blocks may be given again.)
    let kept = false;
    const letGo = () => {
      if (!held) return;
      held = false;
      const free = [];
      keys.forEach((key, i) => {
        const want = wants.get(key);
        want.n -= 1;
        if (want.n > 0) return undefined;
        wants.delete(key);
        // (None of the work that waited for it was begun: no hash was made, none is given back.)
        return want.begun ? free.push(list[i]) : undefined;
      });
      try {
        if (free.length > 0 && !kept) this.dag.shareHash[HASH_AHEAD_DROP]?.(free);
      } catch {
        // Nothing was kept that a check did not ask for, or the hash keeps what it will.
      }
    };
    // (In its turn: one piece of work ahead at a time, #turn. Let go before its turn, it is not begun.)
    const ready = this.#turn(() => {
      if (dropped) return undefined;
      try {
        if (typeof onTurn === 'function') onTurn();
      } catch {
        // The caller's own count of its time.
      }
      for (const key of keys) wants.get(key).begun = true;
      pending = later(list, this.#aheadThreads);
      return pending;
    }).then(() => {
      made = true;
      // (Let go before they were made: what was on its way then is let go of now.)
      if (dropped) letGo();
    });
    return {
      ready,
      drop: (keep = false) => {
        if (dropped) return;
        dropped = true;
        kept = keep === true;
        if (made) return letGo();
        try {
          pending?.stop?.();
        } catch {
          // It ends by itself.
        }
        return undefined;
      },
    };
  }

  // One piece of work ahead at a time, for the whole node: the hashes of one peer's headers,
  // the hashes of a stretch's seats, a list of proofs, each in its turn, in the order they were
  // asked for. So the threads the node was given (`aheadThreads`) are the most that are busy,
  // however many peers answer at once, and headers that several peers send are hashed once:
  // when the turn of the second comes the hash holds them. job: a function that gives a
  // promise, or nothing. The promise given here never rejects.
  #turn(job) {
    const start = () => {
      try {
        return Promise.resolve(job()).then(() => {}, () => {});
      } catch {
        return Promise.resolve();
      }
    };
    const run = this.#aheadBusy === 0 ? start() : this.#aheadTurn.then(start);
    this.#aheadBusy += 1;
    this.#aheadTurn = run.then(() => {
      this.#aheadBusy -= 1;
    });
    return run;
  }

  #aheadBusy = 0;

  // For a header: how many pieces of work ahead that are not let go wait for its hash (n),
  // and whether one of them had its turn (begun: the hash may have been made).
  #aheadWants = new Map();
  // The blocks this node refused, in a sync or fresh on its tip, by id: they get no work
  // ahead again, and are refused from memory when given again as what their header names
  // (#refusedAhead, #remembered). And what was given for a block and read as what its
  // header names (#readAs): every part (`#bound`), or every part a block is judged by up to
  // its seats (`#seated`).
  #noAhead = new Map();
  #seated = new WeakSet();
  #bound = new WeakSet();

  #aheadTurn = Promise.resolve();

  // How many of these headers, from the first, join the chain they are said to go onto by
  // everything a header shows without its hash: each on the one before, not ahead of the
  // clock, with the difficulty the rule gives (the same things checkHeaders asks before it
  // hashes one). Hashes are made ahead for those only, so headers that cost nothing to make
  // buy no hash. It decides nothing: checkHeaders judges every header as it always did.
  #joined(headers, onto) {
    let parent;
    try {
      parent = onto instanceof HeaderRun && this.#runs.has(onto) ? onto.tip : this.at(onto);
    } catch {
      return 0;
    }
    let n = 0;
    for (const header of headers) {
      let h;
      try {
        h = decodeHeader(header);
      } catch {
        break;
      }
      if (!h.prev.equals(parent.id) || h.timeMs > this.now() + HEADER_AHEAD_MS) break;
      const bits = this.dag.bitsRule(parent, h.timeMs);
      if (bits === null || h.bits !== bits) break;
      parent = { id: headerId(header), height: parent.height + 1, bits, timeMs: h.timeMs };
      n += 1;
    }
    return n;
  }

  // How much of what was given for a block is what its header names, read in the order a
  // block is judged (payout.js applyBlock) and at no hash: its body can be read; its
  // coinbase and template are under the header, whole; its seats are the ones the template
  // names, each whole; its shares are the ones the template names on the parent's; none of
  // them is dated ahead of the clock (`seated`: all the share DAG reads is the header's, so
  // what the DAG refuses it for is the block's own). Then the body: one that has dropped
  // its proofs by the roots it kept and its count, a whole one as a fresh block's is before
  // it is held (#named) (`bound`: every part is the header's, and so is any verdict).
  // `hash`: the seat headers the judging of the block will hash, which are hashed ahead
  // where every part of the block is the header's: all of them, where the block is seated.
  // `prunable`: whether a body without proofs may be taken at this depth. `txs`: a block
  // that came fresh has its transactions read already, and no body.
  // `deep`: whether the body is read too (`bound`); without it nothing of the body is
  // hashed, as nothing of it is before a block's header and seats have been judged.
  #readAs(got, header, parentOf, prunable, txsGiven = null, deep = true) {
    const out = { seated: false, bound: false, bare: false, txs: null, hash: [], deep, named: false, whole: 0, late: false, why: null, exact: false };
    // (`why`: what a part that is not the header's is refused for, at no hash and no proof
    // check: a block is held to its header before it is judged, syncChain, acceptBlock.
    // null where every part is, a share or seat dated ahead or not (`late`), or where nothing
    // can be said: its parent cannot be read, a body without proofs comes too early.)
    let parent;
    try {
      // (The parent's head may have to be read from the store: what cannot be read there is
      // not read as anything, and is no fault of the block's.)
      parent = typeof parentOf === 'function' ? parentOf() : parentOf;
    } catch {
      return out;
    }
    if (parent === null) return out;
    const not = (why) => {
      out.why = why;
      return out;
    };
    try {
      const h = decodeHeader(header);
      const t = got.template;
      out.bare = txsGiven === null && got.body.proofRoot !== undefined;
      if (out.bare && !prunable) return out;
      const txs = txsGiven ?? (out.bare ? prunedTxs(got.body) : blockTxs(got.body, this.proofFromWire));
      out.txs = txs;
      const under = underHeader(h, got.coinbase, t);
      if (under !== null) return not(under);
      if (!sharesWhole([{ header, coinbase: got.coinbase, template: t }])) return not('block_parts');
      const listed = nextListFault(got);
      if (listed) return not(listed);
      const unnamed = seatsNamed(got.seats, t.seatRoot);
      if (unnamed !== null) return not(unnamed);
      const late = this.now() + HEADER_AHEAD_MS;
      const ahead = (x) => decodeHeader(x.header).timeMs > late;
      const shares = sharesNamed(got.shares, t.dagRoot, parent.dagRoot, parent.height === 0 ? null : parent.id);
      if (shares !== null) return not(shares.reason);
      if (!sharesWhole(got.shares)) return not('block_parts');
      // (`late`: a share or a seat the template names is dated ahead of the clock. Its date
      // is in its header, which the lists name: the block is not to be judged yet, whatever
      // else is given with it.)
      out.late = [...got.shares, ...got.seats].some(ahead);
      if (!sharesWhole(got.seats)) {
        // (`named`: all the share DAG reads before the seats is the header's, and the seat
        // list is the one the template names; `whole`: how many seats from the first are
        // whole. Such a copy is not judged, and nothing of it is hashed.)
        out.named = true;
        out.whole = got.seats.findIndex((seat) => !sharesWhole([seat]));
        return not('block_parts');
      }
      out.named = true;
      if (out.late) {
        // (Seats before the first one dated ahead are judged before it, as they stand. The
        // body is read all the same: the time may come before the block is judged.)
        out.whole = got.shares.some(ahead) ? 0 : got.seats.findIndex(ahead);
      } else {
        out.seated = true;
        out.whole = got.seats.length;
        out.hash = got.seats.map((seat) => seat.header);
      }
      if (!deep) return out;
      if (out.bare) {
        const kept = tierRoots(got.body);
        if (!(kept.core.equals(t.coreRoot) && kept.delivery.equals(t.deliveryRoot) && kept.proof.equals(t.proofRoot) && BigInt(txs.length) === t.items)) return not('block_template');
        out.bound = !out.late;
        out.exact = out.bound;
        return out;
      }
      const body = blockBody(txs, this.proofWire);
      const named = this.#named({ ...got, txs }, h, parent, body);
      if (named !== null) return not(named.reason);
      // (One with a share or seat dated ahead is held to its header like any other, but is
      // not `bound`: nothing is kept of it but that it is late, and no work is done ahead.)
      out.bound = !out.late;
      // (`exact`: transactions handed over read already are the header's for what is KEPT
      // of the block only as their bytes read back: a verdict is kept on the bytes a header
      // names, never on how a caller in this program wrote them down.)
      out.exact = out.bound && (txsGiven === null || isDeepStrictEqual(txs, blockTxs(body, this.proofFromWire)));
    } catch (e) {
      // What cannot be read is not the header's.
      return not(`malformed:${e.message}`);
    }
    return out;
  }

  // A block that was refused, as it is kept (#refusedAhead), from what was given for it and
  // how it was refused; and whether a block given now is answered from that memory.
  // (`reading(deep)`: the reading, made when it is asked for and no deeper than it must be.)
  // `at`: where the share DAG refused it (share_dag.js `stage`), and which seat.
  // What the DAG refuses before it looks at a seat ('head') is the block's own when its
  // own parts and its shares are the header's (`named`), whatever seats are given; what it
  // refuses a seat for is the block's own when the seats up to that one are whole and the
  // list is the template's (seats are judged in order); anything after the seats, when
  // all of them are (`seated`).
  #remember(id, reading, reason, atDag, judged, at) {
    // (A share or a seat dated ahead: no verdict on the block, but while what is given for
    // it names one that is still ahead of the clock, it is not judged again: `late`. The
    // clock is asked each time, so the block is judged as soon as its time has come.)
    if (atDag && judged && /share_time_ahead$/.test(reason) && reading(false).late) return this.#refusedAhead(id, reason, 'late', true, false);
    if (noVerdict(reason) || /time_ahead/.test(reason)) return;
    const read = reading(!atDag);
    let how = null;
    let seat = null;
    if (!atDag) how = read.bound && read.exact ? 'bound' : null;
    else if (at?.stage === 'head') how = read.named ? 'head' : null;
    else if (at?.stage === 'seats' && Number.isInteger(at.index) && at.index >= 0 && at.index < read.whole && read.named) {
      how = 'seat';
      seat = at.index;
    } else how = read.seated ? 'dag' : null;
    if (how === null) return;
    this.#refusedAhead(id, reason, how, judged && !mayBeOwnFault(reason), read.bare, seat);
  }

  #remembered(id, reading) {
    const before = this.#noAhead.get(hex(id));
    if (before === undefined || !before.judged) return null;
    const read = reading(before.how === 'bound');
    if (before.how === 'late') {
      if (read.late) return before.reason;
      // (Its time has come, by a copy whose lists are the header's: no other copy ends it.)
      if (read.named) this.#noAhead.delete(hex(id));
      return null;
    }
    const same = before.how === 'head' ? read.named
      : before.how === 'seat' ? read.named && before.seat < read.whole
        : before.how === 'dag' ? read.seated
          : read.bound && read.exact && before.bare === read.bare;
    return same ? before.reason : null;
  }

  // A block a sync refused: no work is done ahead for it again, nor for what stands on it in
  // a stretch, whoever gives it. (Which refusals are so remembered: #remember.)
  // And it is not judged again where what is given for it is again seen to be what its
  // header names (workAhead reads that, and hashes and checks nothing for it): the sync
  // answers with the reason it was refused for (syncChain). A block refused by a verdict on
  // what its header names can never hold on that parent, whoever gives it: the node's
  // memory of the blocks of a branch it refused says the same of them (`bad`,
  // block_known_bad). So a
  // block really mined costs its work at this node once; given again it costs its reading.
  // how: 'dag' where the share DAG refused it (all the DAG reads was the header's), 'bound'
  // where it was refused after that and every part was the header's.
  // judged: whether the reason is one the judging of the block itself gave (the payout's
  // answer to a block it could read), and so may be given again from memory. What the
  // sync says before it judges (a body's proofs dropped too early, the work a chain must
  // show for that: those look at the run and at what this node has seen) is not
  // remembered at all. And not
  // `malformed:` (of the block or of a seat), which is also what anything thrown while
  // judging is called, a fault of this node among them, nor public inputs that could not be
  // written, nor a verifier this node does not have: such a block gets no work ahead
  // again, and is judged again each time.
  // bare: whether its body had dropped its proofs when it was refused. A body's own rules
  // are not all asked of a body without proofs (its proofs, their order), so what a whole
  // body was refused for is said again only of a whole body, and the other way round: a
  // node with this memory answers as one without it does, for either form. What the share
  // DAG refused is the same for both.
  // how 'head': the share DAG refused it before it looked at a seat: said again of any copy
  // whose own parts and shares are the header's. how 'seat': the DAG refused the seat at
  // `seat`, and the seats up to it were whole (whatever stood after it): said again of a
  // copy whose seats are whole that far. how 'late': #remember.
  #refusedAhead(id, reason, how, judged, bare, seat = null) {
    if (!Buffer.isBuffer(id) || (this.#noAhead.has(hex(id)) && this.#noAhead.get(hex(id)).how !== 'late')) return;
    this.#noAhead.delete(hex(id));
    this.#noAhead.set(hex(id), { reason, how, judged, bare, seat });
    if (this.#noAhead.size > BAD_MEMO) this.#noAhead.delete(this.#noAhead.keys().next().value);
  }

  // Do ahead the dear work of blocks a peer served for a sync, off the node's one thread and
  // many at a time: the proofs of the blocks are checked, and the hashes of the shares they
  // seat are made, so that the sync that takes the blocks (syncChain) finds them made and the
  // node goes on serving its wallets and peers meanwhile. run, skip: a
  // run of headers this node checked itself (checkHeaders) and how many of them it has taken,
  // as syncChain takes them: the blocks build on this node's tip. served: the blocks a peer
  // served for the headers from there on, in order.
  //
  // It changes nothing of what a block must pass. A block is read here only when it is the one
  // its header names: the coinbase and the template under the header's body root, its list of
  // the next block's digests well formed; its seats those of the template's seat root; its
  // proofs those of the template (the body's roots and item count the template's). So a hash is
  // made and a proof checked ahead only for a block whose work was done over them. And only for
  // a chain that shows the work this node asks of a chain before it takes a body without its
  // proofs (minPrunedWork), and no less than the most it has seen headers show: headers that
  // cost next to nothing buy no checks. The rules of a block that need no proof (its levies,
  // nullifiers, anchors) are still checked when the block is taken, after its proofs were checked
  // here. What is done ahead is bounded: a sync hands blocks over stretch by stretch
  // (SEATS_AHEAD_MOST seats, or one block's), its giver is hung up on at the first that is
  // refused, and the block that was refused gets no work ahead again, whoever gives it
  // (#refusedAhead).
  // A proof that verified is given to the check that asks for it, in place of a run of the
  // verifier (remember); every other proof, one that did not verify above all, is judged by the
  // verifier itself when the block is taken, as if nothing had been checked ahead. The public
  // inputs of a Reserve transaction carry what the chain mints for it: its proof is checked
  // ahead with what the chain would mint as the ledger stands now, and that verdict serves
  // only a check that has those same public inputs (QLedger.proofCheck). A hash made here is read by the check of its seat from the hash itself.
  //
  // onTurn, onRest: called when a part of the work (the hashes, the proofs) begins and when
  // it has ended: each part waits its turn behind other work ahead, which is not this
  // stretch's own.
  // Gives { ready, made, drop() } at once. `ready` resolves when the work has ended (it never
  // rejects), `made` is then how many proofs wait, and drop() lets go of the proofs and hashes
  // no check asked for; before the work has ended it gives the work up, and nothing of it will
  // wait. The caller drops it when the blocks have been taken or refused, so the node keeps a
  // verdict and a hash only for what a check of its own asked for, as it does without this.
  workAhead(run, skip, served, onTurn, onRest) {
    const memo = this.#memo;
    const mine = new Set();
    let dropped = false;
    let pending = null;
    let hashes = null;
    const handle = {
      made: 0,
      ready: Promise.resolve(),
      drop: (keep = false) => {
        dropped = true;
        pending?.stop?.();
        hashes?.drop(keep);
        for (const key of mine) if (memo.ahead.get(key) === mine) memo.ahead.delete(key);
        mine.clear();
        handle.made = 0;
      },
    };
    if (this.#aheadBy === null || this.halted || !(run instanceof HeaderRun) || !this.#runs.has(run) || !Number.isSafeInteger(skip) || skip < 0 || skip >= run.length || !Array.isArray(served) || served.length > run.length - skip) return handle;
    if (!(skip === 0 ? run.base : run.chain[skip - 1]).id.equals(this.tip.id)) return handle;
    const total = this.work + run.work - (skip === 0 ? 0n : run.cum[skip - 1]);
    if (total < this.minPrunedWork || total < this.bestWork) return handle;
    const items = [];
    const keys = [];
    const seats = [];
    try {
      for (let i = 0; i < served.length && items.length < PROOFS_AHEAD_MOST; i++) {
        const got = served[i];
        // (A block remembered as refused is read like any other, and nothing is hashed or
        // checked for it: read as its header's, it is refused from memory, syncChain.)
        const key = hex(run.chain[skip + i].id);
        // No seat is hashed ahead, and no proof checked, for more of a block than is read as
        // what its header names (#readAs), and none where a share or a seat is dated ahead
        // of the clock.
        const parent = i === 0 ? this.#known(this.tip.id) : { id: run.chain[skip + i - 1].id, height: 1, dagRoot: served[i - 1].template.dagRoot };
        const read = this.#readAs(got, run.headers[skip + i], parent, proofsPrunable(this.height + i + 1, this.height + run.length - skip));
        // (One remembered only until its time came is like any other block once it has.)
        if (this.#noAhead.get(key)?.how === 'late' && !read.late && read.named) this.#noAhead.delete(key);
        const again = this.#noAhead.has(key);
        // (No more seats than SEATS_AHEAD_MOST for a stretch, or all those of its first block
        // where that block seats more: a sync hands over no more blocks at once than have that
        // many, or one block, peer.js #take. So no seat of a sync is hashed on the node's
        // thread where hashes can be made ahead at all (pow.js laterThreads), and a block that
        // is refused for its seats has its own seats hashed, no other's.)
        if (!again && read.bound) for (const header of read.hash) if (i === 0 || seats.length < SEATS_AHEAD_MOST) seats.push(header);
        if (read.seated) this.#seated.add(got);
        if (read.bound) this.#bound.add(got);
        if (!read.bound || again) break;
        if (read.bare) continue;
        const { txs } = read;
        for (const tx of txs) {
          const check = this.ledger.proofCheck(tx);
          if (check === null || typeof memo.seen[check.kind]?.has !== 'function') continue;
          const key = memoKey(check.kind, this.proofWire, check.pub, check.proof);
          if (memo.seen[check.kind].has(key) || memo.ahead.has(key) || keys.includes(key)) continue;
          if (items.length >= PROOFS_AHEAD_MOST) break;
          items.push(check);
          keys.push(key);
        }
      }
    } catch {
      // What cannot be read is the sync's to refuse. The blocks read before it are done.
    }
    // The hashes first, then the proofs: one kind of work at a time, so that both together use
    // no more threads than the node was given (`aheadThreads`).
    const tell = (f) => () => {
      try {
        if (typeof f === 'function') f();
      } catch {
        // The caller's own count of its time.
      }
    };
    const begin = tell(onTurn);
    const rest = tell(onRest);
    if (seats.length > 0) hashes = this.hashesAhead(seats, undefined, begin);
    const hashed = hashes ? hashes.ready.then(rest) : null;
    handle.ready = Promise.resolve(hashed).then(() => (dropped || items.length === 0 ? undefined : this.#turn(() => {
      if (dropped) return undefined;
      begin();
      try {
        pending = this.#aheadBy(items);
      } catch {
        pending = null;
      }
      return Promise.resolve(pending).then((n) => {
        pending = null;
        if (dropped || !Number.isSafeInteger(n) || n < 0 || n > items.length) return;
        for (let i = 0; i < n; i++) {
          // (A proof a check asked for and judged meanwhile is in the memo: nothing waits for it.)
          if (memo.seen[items[i].kind].has(keys[i]) || memo.ahead.has(keys[i])) continue;
          memo.ahead.set(keys[i], mine);
          mine.add(keys[i]);
        }
        handle.made = mine.size;
      }, () => {
        pending = null;
      }).then(rest);
    })));
    return handle;
  }

  // A block of this node's own chain as the next header builds on it: { id, height, bits, timeMs }.
  at(height) {
    if (height === 0) return this.genesis;
    if (!Number.isSafeInteger(height) || height < 1 || height > this.height) throw new Error('qr_node_height');
    const head = this.store.head(height);
    const h = decodeHeader(head.header);
    return { id: head.id, height, bits: h.bits, timeMs: h.timeMs };
  }

  // Is this header the block of this node's own chain at this height, byte for byte? Its work
  // was shown when the block was taken, so it is not hashed again.
  #own(height, header) {
    if (!Number.isSafeInteger(height) || height < 1 || height > this.height) return false;
    try {
      return Buffer.isBuffer(header) && this.store.head(height).header.equals(header);
    } catch {
      return false;
    }
  }

  // How many of these headers, the first said to be at height `from`, are this node's own blocks
  // before the first that is not. Each header names the one before, so where a list leaves this
  // node's chain is found by halves.
  ownFirst(headers, from) {
    return this.#ownAmong(headers.length, (i) => headers[i], from);
  }

  #ownAmong(count, header, from) {
    let own = 0;
    for (let most = count; own < most;) {
      const mid = Math.ceil((own + most) / 2);
      if (this.#own(from + mid - 1, header(mid - 1))) own = mid;
      else most = mid - 1;
    }
    return own;
  }

  // Would a block of this id at this height leave the pinned block (checkpoint)?
  #leavesPin(height, id) {
    return this.checkpoint !== null && height === this.checkpoint.height && !id.equals(this.checkpoint.id);
  }

  // Is a block of this id at this height, off the tip, on a branch that can never be followed?
  // Another block at the pinned height; or, once this node's chain holds the pin, any block at
  // or below that height: the pinned block names its parents, so a branch from below it holds
  // it only by being this chain.
  #offPin(height, id) {
    const pin = this.checkpoint;
    if (pin === null) return false;
    return this.#leavesPin(height, id) || (this.height >= pin.height && height <= pin.height);
  }

  // What a header on this block must be before its work is looked at: it names the block, is
  // not from this node's future, and has the difficulty the rule gives. No hash of work is made.
  // stated: its time by this node's clock is not looked at here, but once its work is shown
  // (showWork).
  // { block } (the header as the next one builds on it) or { reason }.
  #joins(parent, header, stated = false) {
    let h;
    try {
      h = decodeHeader(header);
    } catch (e) {
      return { reason: `malformed:${e.message}` };
    }
    if (!h.prev.equals(parent.id)) return { reason: 'header_prev' };
    if (!stated && h.timeMs > this.now() + HEADER_AHEAD_MS) return { reason: 'block_time_ahead' };
    const bits = this.dag.bitsRule(parent, h.timeMs);
    if (bits === null) return { reason: 'share_time' };
    if (h.bits !== bits) return { reason: 'share_bits' };
    return { block: { id: headerId(header), height: parent.height + 1, bits, timeMs: h.timeMs } };
  }

  // Take headers as they state themselves, in order: everything checkHeaders asks of them but
  // their work, which is summed as their bits state it, at no hash, and their times by this node's
  // clock, which are looked at when the work is shown. onto: stated headers to go
  // on with (they are what is returned), or the height of the block of this node's chain the
  // first header builds on. { ok: true, run } or { ok: false, reason, height }.
  // What is given back is no run of checked headers: showWork makes one of it.
  stateHeaders(headers, onto) {
    const failAt = (reason, height) => ({ ok: false, reason, height });
    let run;
    try {
      // (Once their work is being shown nothing is added to them.)
      if (onto instanceof StatedRun && (!this.#stated.has(onto) || onto.order !== null)) throw new Error('qr_node_stated');
      run = onto instanceof StatedRun ? onto : new StatedRun(this.at(onto));
    } catch (e) {
      return failAt(`malformed:${e.message}`, this.height);
    }
    if (!Array.isArray(headers)) return failAt('malformed:sync', run.tip.height);
    this.#stated.add(run);
    for (const header of headers) {
      const height = run.tip.height + 1;
      const { block, reason } = this.#joins(run.tip, header, true);
      if (reason !== undefined) return failAt(reason, height);
      if (this.#leavesPin(height, block.id)) return failAt('header_checkpoint', height);
      run.push(header, block);
    }
    return { ok: true, run };
  }

  // The order in which stated headers show their work: the heaviest first, and of two that state
  // the same the lower one. This node's own blocks, the first headers of a list, are left out:
  // their work is known (#own).
  #showOrder(run) {
    if (run.order !== null) return run.order;
    const { length } = run;
    const own = this.#ownAmong(length, (i) => run.header(i), run.base.height + 1);
    // (Sorted as numbers: how much lighter than the heaviest, and then the place.)
    const bits = Uint32Array.from({ length: length - own }, (_, i) => headerBits(run.header(own + i)));
    const top = bits.reduce((a, b) => Math.max(a, b), 0);
    run.order = Uint32Array.from(Float64Array.from(bits, (b, i) => (top - b) * length + own + i).sort(), (key) => key % length);
    return run.order;
  }

  // The headers, `count` at most, whose work showWork looks at next: what hashesAhead is given
  // for it.
  unshown(run, count) {
    if (!this.#stated.has(run)) return [];
    return Array.from(this.#showOrder(run).subarray(run.shown, run.shown + count), (i) => run.header(i));
  }

  // Does this header show the work these bits ask? true, or the reason: 'block_work', or 'pow_error'
  // where no hash could be made. Its hash is kept only if it does: kept for one that does not, it
  // would answer the next who gives it sooner than a node that never saw it.
  #showsWork(header, bits) {
    const meets = () => meetsWork(this.dag.shareHash(header), blockWork(bits));
    try {
      return (this.#memo.unkept ? meets() : this.keeping(meets, (ok) => ok)) ? true : 'block_work';
    } catch {
      return 'pow_error';
    }
  }

  // Look at the work of the next headers of a stated list, `count` at most, in the order above.
  // enough: asked after each one, is it to stop there for now?
  // { ok: true, run: null } while some are left, { ok: true, run } with the run of checked
  // headers when every one has shown its work, or { ok: false, reason, height }. Of a list that has
  // shown it, the first header from this node's future is said to be early.
  showWork(stated, count, enough = () => false) {
    const failAt = (reason, height) => ({ ok: false, reason, height });
    if (!this.#stated.has(stated) || !Number.isSafeInteger(count) || count < 1) return failAt('malformed:sync', this.height);
    const order = this.#showOrder(stated);
    for (const i of order.subarray(stated.shown, stated.shown + count)) {
      const height = stated.base.height + 1 + i;
      const header = stated.header(i);
      const shown = this.#showsWork(header, headerBits(header));
      if (shown !== true) return failAt(shown, height);
      stated.shown += 1;
      if (enough()) break;
    }
    if (stated.shown < order.length) return { ok: true, run: null };
    this.#stated.delete(stated);
    const latest = this.now() + HEADER_AHEAD_MS;
    for (let i = 0; i < stated.length; i++) {
      if (decodeHeader(stated.header(i)).timeMs > latest) return failAt('block_time_ahead', stated.base.height + 1 + i);
    }
    const run = new HeaderRun(stated.base);
    let id = stated.tip.id;
    for (let i = stated.length - 1; i >= 0; i--) {
      // (Each header names the id of the one before it.)
      const header = stated.header(i);
      const { prev, bits, timeMs } = decodeHeader(header);
      run.headers[i] = header;
      run.chain[i] = { id, height: stated.base.height + 1 + i, bits, timeMs };
      id = prev;
    }
    for (const { bits } of run.chain) run.cum.push(run.work + blockWork(bits));
    this.#runs.add(run);
    return { ok: true, run };
  }

  // Check headers in order and keep them as a run: each joins the one before, is not from this
  // node's future, has the difficulty the rule gives, and shows its work. onto: a run to go on
  // with (it is the run returned), or the height of the block of this node's chain the first
  // header builds on. { ok: true, run } or { ok: false, reason, height }; a run that failed in
  // the middle keeps what held before.
  checkHeaders(headers, onto) {
    const failAt = (reason, height) => ({ ok: false, reason, height });
    let run;
    try {
      run = onto instanceof HeaderRun && this.#runs.has(onto) ? onto : new HeaderRun(this.at(onto));
    } catch (e) {
      return failAt(`malformed:${e.message}`, this.height);
    }
    if (!Array.isArray(headers)) return failAt('malformed:sync', run.tip.height);
    this.#runs.add(run);
    for (const header of headers) {
      const height = run.tip.height + 1;
      const { block, reason } = this.#joins(run.tip, header);
      if (reason !== undefined) return failAt(reason, height);
      const { bits } = block;
      // (Not this node's own block at that height: its work is known, #own.)
      if (!this.#own(height, header)) {
        const shown = this.#showsWork(header, bits);
        if (shown !== true) return failAt(shown, height);
      }
      if (this.#leavesPin(height, block.id)) return failAt('header_checkpoint', height);
      run.cum.push(run.work + blockWork(bits));
      run.headers.push(header);
      run.chain.push(block);
    }
    return { ok: true, run };
  }

  // A header alone, as a peer names a block before sending it: is it a block this node could
  // take, and does it know it already? Nothing is changed and nothing held.
  // { ok: true, id, known, onTip } or { ok: false, reason } ('block_orphan' when the node does
  // not have its parent). Its work is checked, so a header that passes cost a block's work.
  checkHeader(header) {
    const fail = (reason) => ({ ok: false, reason });
    let h;
    let id;
    try {
      h = decodeHeader(header);
      id = headerId(header);
    } catch (e) {
      return fail(`malformed:${e.message}`);
    }
    const key = hex(id);
    if (this.index.has(key) || this.side.has(key)) return { ok: true, id, known: true, onTip: false };
    if (this.bad.has(key)) return fail('block_known_bad');
    let parent;
    try {
      parent = this.#known(h.prev);
    } catch {
      return fail('block_orphan');
    }
    if (!parent) return fail('block_orphan');
    const bits = this.dag.bitsRule(parent, h.timeMs);
    if (bits === null) return fail('share_time');
    if (h.bits !== bits) return fail('share_bits');
    const shown = this.#showsWork(header, bits);
    if (shown !== true) return fail(shown);
    // (Its time by this node's clock last, once it has shown its work.)
    if (h.timeMs > this.now() + HEADER_AHEAD_MS) return fail('block_time_ahead');
    return { ok: true, id, known: false, onTip: h.prev.equals(this.tip.id) };
  }

  // What a block that builds on `id` builds on: { id, height, bits, timeMs, work, dagRoot }, of
  // a block of the chain within reach or of a held one; null for any other.
  #known(id) {
    const key = hex(id);
    const height = this.index.get(key);
    if (height === 0) return this.genesis;
    if (height !== undefined) {
      const head = this.store.head(height);
      const h = decodeHeader(head.header);
      return { id: head.id, height, bits: h.bits, timeMs: h.timeMs, work: head.work, dagRoot: head.template.dagRoot };
    }
    return this.side.get(key) ?? null;
  }

  // A block that does not build on the tip.
  #tried = new Map();
  #triedNote(key, result) {
    this.#tried.delete(key);
    this.#tried.set(key, { tip: hex(this.tip.id), at: BigInt(this.now()) });
    if (this.#tried.size > BAD_MEMO) this.#tried.delete(this.#tried.keys().next().value);
    return result;
  }
  #triedNow(key) {
    const t = this.#tried.get(key);
    if (t === undefined) return null;
    const now = BigInt(this.now());
    // (`reorg_tried`: nothing was judged now, so the answer names no fault of the block or
    // of its giver, whatever the try was refused for.)
    if (t.tip === hex(this.tip.id) && now >= t.at && now - t.at < REORG_AGAIN_MS) return { ok: false, reason: 'reorg_tried', index: -1 };
    this.#tried.delete(key);
    return null;
  }

  #offTip(block, h, coinbase) {
    const fail = (reason) => ({ ok: false, reason, index: -1 });
    const id = headerId(block.header);
    const key = hex(id);
    if (this.index.has(key)) return fail('block_known');
    // (Tried on this tip a moment ago, and not taken for a reason that is no verdict: the
    // same answer, at no work, #triedNote.)
    const tried = this.#triedNow(key);
    if (tried !== null) return tried;
    if (this.side.has(key)) {
      // A held block whose branch could not be checked the last time is tried again.
      const held = this.side.get(key);
      // (Held while this node was below the pinned height, its branch now leaves the pin.)
      if (this.#offPin(held.height, held.id)) {
        this.#dropSide(key);
        this.#trimSide();
        return fail('block_checkpoint');
      }
      if (held.again && held.work > this.work) return this.#reorg(key);
      return fail('block_known');
    }
    if (this.bad.has(key)) return fail('block_known_bad');
    let parent;
    try {
      parent = this.#known(h.prev);
    } catch (e) {
      this.halted = `qr_node_store:${e.message}`;
      return fail('node_halted');
    }
    // A parent the node does not have, or one too far down to go back to.
    if (!parent) return fail('block_orphan');
    // Not held, and no work counted for it: a block whose branch leaves the pinned block.
    if (this.#offPin(parent.height + 1, id)) return fail('block_checkpoint');
    // The header alone: its time is after its parent's, its bits are the ones its parent
    // gives, and its work is done. A held block so costs its maker a block's work.
    const bits = this.dag.bitsRule(parent, h.timeMs);
    if (bits === null) return fail('share_time');
    if (h.bits !== bits) return fail('share_bits');
    const shown = this.#showsWork(block.header, bits);
    if (shown !== true) return fail(shown);
    let head;
    let body;
    try {
      // Only the block its header names is held: no other body can stand in its place.
      const whole = blockBody(block.txs, this.proofWire);
      const other = this.#named(block, h, parent, whole);
      if (other) return { ok: false, ...other };
      // The node's own copy, in the form the store keeps: of the template, its own parts and
      // nothing a sender hung on it.
      const template = Object.fromEntries(TEMPLATE_KEYS.map((k) => [k, block.template[k]]));
      head = encodeState({ id, header: block.header, coinbase, template, shares: block.shares, seats: block.seats, next: block.next });
      body = encodeState(whole);
    } catch (e) {
      return fail(`malformed:${e.message}`);
    }
    const entry = {
      id, height: parent.height + 1, bits, timeMs: h.timeMs, work: parent.work + blockWork(bits), prev: hex(h.prev), dagRoot: Buffer.from(block.template.dagRoot),
      head, body, bytes: head.length + body.length,
    };
    if (entry.bytes > this.sideMaxBytes) return fail('block_side_full');
    this.side.set(key, entry);
    this.sideBytes += entry.bytes;
    if (entry.work > this.bestWork) this.bestWork = entry.work;
    // More work than the chain: the node goes over. Equal work: the chain it saw first stays.
    if (entry.work > this.work) return this.#reorg(key);
    this.#trimSide();
    return this.side.has(key) ? { ok: true, side: true, id } : fail('block_side_full');
  }

  // Is every part of this block the one its header names? Told from the block and its parent
  // alone, before the block is held: the template and the coinbase are under the header's body
  // root; the shares are the ones the template's DAG root names on the parent's; the
  // transactions give the template's three body roots, its item count and the bytes it counts,
  // and that is no more than a fresh block may count. A block that passes can still be
  // invalid, but then its header is: nothing else fits it. null, or { reason, index }.
  #named(block, h, parent, body) {
    const fail = (reason, index = -1) => ({ reason, index });
    const t = block.template;
    const under = underHeader(h, block.coinbase, t);
    if (under !== null) return fail(under);
    const shares = sharesNamed(block.shares, t.dagRoot, parent.dagRoot, parent.height === 0 ? null : parent.id);
    if (shares) return shares;
    const seats = seatsNamed(block.seats, t.seatRoot);
    if (seats) return fail(seats);
    // Each share and each seat whole too (its own coinbase and template under its own
    // header, and nothing beside them), and the block's own parts likewise: the lists above
    // name them by their headers alone, and what is held is the header's own, every part.
    if (!sharesWhole(block.shares) || !sharesWhole(block.seats) || (Buffer.isBuffer(block.header) && !sharesWhole([{ header: block.header, coinbase: block.coinbase, template: t }]))) return fail('block_parts');
    const own = blockBytes(block.txs, this.ledger.proofBytes);
    if (own === null) return fail('malformed:bytes');
    // The list's digests count with the transactions (C-1003, PROT F2); acceptBlock checked it.
    const bytes = own + NEXT_DIGEST_BYTES * block.next.length;
    const roots = tierRoots(body);
    const same = roots.core.equals(t.coreRoot) && roots.delivery.equals(t.deliveryRoot) && roots.proof.equals(t.proofRoot) && BigInt(body.items.length) === t.items && BigInt(bytes) === t.bytes;
    return same ? null : fail('block_template');
  }

  #dropSide(key) {
    const entry = this.side.get(key);
    if (!entry) return;
    this.side.delete(key);
    this.sideBytes -= entry.bytes;
  }

  // Keep the held blocks within their bounds: none whose parent is neither on the chain within
  // reach nor held, and no more than the limits allow.
  #trimSide() {
    for (let again = true; again;) {
      again = false;
      for (const [key, e] of this.side) {
        if (!this.index.has(e.prev) && !this.side.has(e.prev)) {
          this.#dropSide(key);
          again = true;
        }
      }
    }
    while (this.side.size > SIDE_MAX_BLOCKS || this.sideBytes > this.sideMaxBytes) {
      // The end of a branch with the least work behind it; of equals, the one held longest.
      const parents = new Set([...this.side.values()].map((e) => e.prev));
      let least = null;
      for (const [key, e] of this.side) if (!parents.has(key) && (least === null || e.work < this.side.get(least).work)) least = key;
      this.#dropSide(least);
    }
  }

  // Go over to the branch that ends in the held block `tipKey`: back to the block both chains
  // share, then the branch's blocks, each through the same checks as a block on the tip. If
  // one does not hold, the node is put back exactly where it was.
  #reorg(tipKey) {
    const fail = (reason, index = -1) => ({ ok: false, reason, index });
    const branch = [];
    let at = tipKey;
    for (; this.side.has(at); at = this.side.get(at).prev) branch.unshift(at);
    const fork = this.index.get(at);
    const top = this.height;
    // (No branch here leaves the pinned block: #offTip holds none, and drops any held before
    // this node's chain reached the pinned height.)
    const was = { state: encodeState(this.dumpState()), work: this.work };
    const back = () => {
      this.#loadState(decodeState(was.state));
      this.work = was.work;
    };
    let left;
    let base;
    let forkSeats;
    try {
      // The blocks to leave, read before anything moves.
      left = [];
      for (let h = fork + 1; h <= top; h++) left.push({ head: this.store.head(h), body: this.store.body(h) });
      // (The seats of the block the branch builds on: its first block commits a run of them.)
      forkSeats = fork === 0 ? [] : this.store.head(fork).seats;
      base = this.#baseFor(fork);
    } catch (e) {
      this.halted = `qr_node_store:${e.message}`;
      return fail('node_halted');
    }
    if (base === null) return fail('reorg_too_deep');
    // The branch could not be checked now: the node is where it was, the branch stays held,
    // and its last block is tried again when it is offered again.
    const later = (refusal) => {
      back();
      this.side.get(tipKey).again = true;
      return this.#triedNote(tipKey, fail(`reorg_refused:${refusal.reason}`, refusal.index));
    };
    let applied;
    try {
      if (base === 0) this.#loadFresh();
      else this.#loadSnapshot(base);
      for (let h = base + 1; h <= fork; h++) {
        applied = this.#replay(h);
        if (!applied.ok && !this.halted && noVerdict(applied.reason)) return later(applied);
        if (!applied.ok) throw new Error(`qr_node_rewind:${applied.reason}`);
      }
    } catch (e) {
      // The node's own stored chain did not apply again: nothing may be built on that.
      if (!this.halted) this.halted = `qr_node_store:${e.message}`;
    }
    if (this.halted) return fail('node_halted');
    delete this.side.get(tipKey).again;
    const taken = [];
    for (const key of branch) {
      const entry = this.side.get(key);
      const head = decodeState(entry.head);
      const body = decodeState(entry.body);
      try {
        applied = this.#apply(this.#whole(head, body));
      } catch (e) {
        applied = fail(`malformed:${e.message}`);
      }
      if (this.halted) return fail('node_halted');
      if (applied.ok && !applied.id.equals(entry.id)) applied = fail('block_id');
      if (!applied.ok && noVerdict(applied.reason)) return later(applied);
      if (!applied.ok) {
        back();
        // The block that failed and all that stands on it go. It is remembered: a held block
        // is the one its header names, every part of it whole (#named), so the fault is the
        // header's own and no other body will mend it. Not where the reason is one that can
        // also name a fault of this node (mayBeOwnFault): that block may hold another time.
        const own = mayBeOwnFault(applied.reason);
        if (!own) this.bad.add(key);
        if (this.bad.size > BAD_MEMO) this.bad.delete(this.bad.values().next().value);
        this.#dropSide(key);
        this.#trimSide();
        // (Not remembered as bad: not tried again on this tip at once either, whichever
        // block of the branch is given again, the one that failed or the one that was given.)
        const refused = fail(`reorg_refused:${applied.reason}`, applied.index);
        if (own) {
          this.#triedNote(key, refused);
          if (key !== tipKey) this.#triedNote(tipKey, refused);
        }
        return refused;
      }
      this.work = entry.work;
      taken.push({ key, head: { ...head, work: entry.work, credits: creditsOf(applied) }, body });
    }
    let returned;
    try {
      // The folder follows: snapshots and blocks above the fork go, the branch comes in. A
      // stop at any moment leaves a chain that ends somewhere on the new branch.
      for (const h of this.store.states()) if (h > fork) this.store.dropState(h);
      this.store.dropFrom(fork + 1);
      taken.forEach((t, i) => this.store.putBlock(fork + 1 + i, t.head, t.body));
      this.#snapshot();
      for (const { head } of left) this.index.delete(hex(head.id));
      taken.forEach((t, i) => {
        this.index.set(t.key, fork + 1 + i);
        this.#dropSide(t.key);
      });
      while (this.index.size > REORG_MAX_DEPTH + 1) this.index.delete(this.index.keys().next().value);
      // The blocks left are held from now on: the node can come back to them.
      left.forEach(({ head, body }, i) => {
        const h = decodeHeader(head.header);
        const { work, ...rest } = head;
        const entry = { id: head.id, height: fork + 1 + i, bits: h.bits, timeMs: h.timeMs, work, prev: hex(h.prev), dagRoot: head.template.dagRoot, head: encodeState(rest), body: encodeState(body) };
        entry.bytes = entry.head.length + entry.body.length;
        this.side.set(hex(head.id), entry);
        this.sideBytes += entry.bytes;
      });
      this.#trimSide();
      // Their transactions go back to the mempool, as far as the new chain still takes them.
      // (A body of theirs that has lost its proofs has none to give.)
      const txs = left.flatMap(({ body }) => (body.proofRoot === undefined ? blockTxs(body, this.proofFromWire) : []));
      returned = this.mempool.afterReorg(txs);
      this.shares.refresh();
      // So do the shares their blocks committed, to the share pool: a share the new chain
      // has not committed, and whose parent it has, can ride in its next block. A miner does
      // not lose a share because the block that carried it lost.
      for (const { head } of left) for (const share of [...head.shares, ...head.seats]) this.shares.add(share, 0);
      // And the seats the branch's blocks cut, as when a block is taken on the tip.
      this.#seatsBack(forkSeats, taken.map((t) => t.head));
    } catch (e) {
      this.halted = `qr_node_store:${e.message}`;
      return fail('node_halted');
    }
    this.#pruneSome(taken.length);
    return { ...applied, reorg: { fork, left: left.length, taken: taken.length, returned } };
  }

  // The height to go back to `fork` from: the newest snapshot at or below it (0: the state
  // before any block) from which every stored block up to `fork` can be applied again, which
  // needs its proofs. null when there is none.
  #baseFor(fork) {
    let base = 0;
    for (const h of this.store.states()) {
      if (h > fork) continue;
      base = h;
      break;
    }
    for (let h = base + 1; h <= fork; h++) if (this.store.body(h).proofRoot !== undefined) return null;
    return base;
  }

  // A block whose body has dropped its proofs, through the same path: every check but the
  // proofs themselves. Its size is the one its template names, under its header.
  #applyPruned(shareBlock, body) {
    return this.#apply({ ...shareBlock, txs: null }, { body });
  }

  // The headers of the chain from height `from` to `to`, as a peer serves them for a sync.
  headers(from, to = this.height) {
    if (!Number.isSafeInteger(from) || !Number.isSafeInteger(to) || from < 1 || to > this.height) throw new Error('qr_node_height');
    const out = [];
    for (let h = from; h <= to; h++) out.push(this.store.head(h).header);
    return out;
  }

  // The block at `height` as a peer serves it for a sync: its coinbase, template and shares,
  // and its body as the node holds it (whole, or without its proofs). The bytes the block
  // counted are in the template.
  serve(height) {
    if (!Number.isSafeInteger(height) || height < 1 || height > this.height) throw new Error('qr_node_height');
    const head = this.store.head(height);
    return { coinbase: decodeCoinbase(head.coinbase), template: head.template, shares: head.shares, seats: head.seats, next: head.next, body: this.store.body(height) };
  }

  // A wallet's scan-only body of the block at `height` (R158): the cores and the delivery
  // ciphertexts, the proofs dropped and their root kept, with the coinbase and the template that
  // bind it to the header (a wallet reads it with scan.js). Served only for a block whose proofs
  // this node checked when it took it, whether it has dropped them since or not: a block it
  // took without its proofs in a sync is refused (scan_unchecked), for no proof of it was
  // checked here. With it go the block's credits, in their order in the claim tree, the same
  // list to every wallet: the template's claim root binds them, so a wallet checks them as it
  // checks the notes, and finds its own from the share secrets its miner kept (PL-14 B).
  // Returns { ok: true, coinbase, template, body, credits } or { ok: false, reason }.
  serveScan(height) {
    if (!Number.isSafeInteger(height) || height < 1 || height > this.height) throw new Error('qr_node_height');
    const head = this.store.head(height);
    if (head.bare === true) return { ok: false, reason: 'scan_unchecked' };
    const body = this.store.body(height);
    return { ok: true, coinbase: decodeCoinbase(head.coinbase), template: head.template, body: body.proofRoot === undefined ? pruneProofs(body) : body, credits: head.credits };
  }

  // What the block at `height` holds, from its head alone: how many shares, how many
  // transactions of how many bytes (what its header-bound template counts, less the digests of
  // its list, which count there too: C-1003), and how many transactions it names for the next
  // block. A peer goes by
  // these for how long the block may be as it is sent, before it reads the body.
  sizes(height) {
    if (!Number.isSafeInteger(height) || height < 1 || height > this.height) throw new Error('qr_node_height');
    const head = this.store.head(height);
    return { shares: head.shares.length, txs: Number(head.template.items), bytes: Number(head.template.bytes) - NEXT_DIGEST_BYTES * head.next.length, next: head.next.length, seats: head.seats.length };
  }

  // Are this coinbase and template the ones this header names, and does the template count no
  // more bytes than a fresh block may? Told from the three alone, before any of the block's
  // body is held: so what the header says of the block's size can be relied on by whoever
  // asks for the body. null, or the reason a block with them is refused for.
  templateFault(header, coinbase, template) {
    try {
      return underHeader(decodeHeader(header), coinbase, template);
    } catch (e) {
      return `malformed:${e.message}`;
    }
  }

  // Sync: take the chain that `headers` name (128-byte headers), with fetch(height) giving each
  // block as a peer serves it (serve()). The first header builds on this node's tip, or on
  // genesis: a chain from genesis is taken in place of the node's own only when its headers
  // show strictly more work, and the node's own chain stands until the whole of the other has
  // been checked.
  // First every header is checked, alone: its link, its time, the bits its parent gives, its
  // work. Only then are bodies asked for. A body may come without its proofs when its block is
  // 1,000 or more below the last of these checked headers, the headers show the work this
  // node was told to ask for (minPrunedWork), and the node has seen no chain of headers with
  // more work than these (a node with a checkpoint takes no chain without the pinned block, so
  // a body more than 1,000 deep is of a chain that holds it, security audit #2); it then goes through every check but the proofs (its header commits
  // to the proof root it kept). Any other body is whole and is checked in full. All or nothing:
  // if one block does not hold, the node is put back where it was.
  // { ok: true, height, pruned, whole } (with `left`, the blocks of its own chain it gave up,
  // when it took a chain from genesis) or { ok: false, reason, height }.
  // take: a sync a part at a time. Every header given is checked as always, and a body
  // without proofs is judged against all of them; then only the first `take` blocks are asked
  // for and taken (all or nothing), and the result says how many headers are left (`more`).
  // The next part gives those headers again. A chain that takes the place of the node's own
  // is taken whole or not at all.
  //
  // In place of headers a run this node checked itself (checkHeaders) may be given, with
  // `skip`: how many of its headers the node has taken already. Its headers are not checked
  // again, so a long sync in parts checks each header once.
  syncChain(given, fetch, { take, skip = 0, ...other } = {}) {
    const failAt = (reason, height) => ({ ok: false, reason, height });
    if (this.halted) return failAt('node_halted', this.height);
    if (typeof fetch !== 'function' || Object.keys(other).length > 0) return failAt('malformed:sync', this.height);
    let run = given;
    let over = false;
    if (given instanceof HeaderRun) {
      if (!this.#runs.has(run) || !Number.isSafeInteger(skip) || skip < 0 || skip >= run.length) return failAt('malformed:sync', this.height);
      // The run's first headers, from genesis, to a node that has a chain: they take its place.
      over = this.height > 0 && run.base.height === 0 && skip === 0;
      // Any other part builds on this node's tip.
      if (!over && !(skip === 0 ? run.base : run.chain[skip - 1]).id.equals(this.tip.id)) return failAt('header_prev', this.height + 1);
    } else {
      if (!Array.isArray(given) || given.length === 0 || skip !== 0) return failAt('malformed:sync', this.height);
      try {
        over = this.height > 0 && decodeHeader(given[0]).prev.equals(this.genesis.id);
      } catch (e) {
        return failAt(`malformed:${e.message}`, this.height + 1);
      }
      const checked = this.checkHeaders(given, over ? 0 : this.height);
      if (!checked.ok) return checked;
      run = checked.run;
    }
    // The run's headers from `skip` on are read where they are: a copy of those still to
    // come, for each part of a long sync, would be the square of its length.
    const ahead = run.length - skip;
    if (take !== undefined && (!Number.isSafeInteger(take) || take < 1 || take > ahead)) return failAt('malformed:sync', this.height);
    const count = take ?? ahead;
    const start = over ? 0 : this.height;
    const top = start + ahead;
    const total = (over ? 0n : this.work) + run.work - (skip === 0 ? 0n : run.cum[skip - 1]);
    // The node leaves its chain only for more work, as in any fork choice; a tie stays put.
    if (over && total <= this.work) return failAt('sync_not_heavier', 1);
    if (over && count !== ahead) return failAt('sync_take', 1);
    // A chain from genesis that would take the pinned block off this node's chain and not reach
    // that height itself (headers past it hold it: checkHeaders). Its work is not counted.
    const pin = this.checkpoint;
    if (over && pin !== null && this.height >= pin.height && top < pin.height) return failAt('reorg_checkpoint', top);
    const known = this.bestWork;
    if (total > this.bestWork) this.bestWork = total;

    const was = { state: encodeState(this.dumpState()), work: this.work, index: this.index, store: this.store };
    const added = [];
    let wrote = false;
    // What was given for the block being judged, and whether the share DAG refused it.
    let last = null;
    let atDag = false;
    let judged = false;
    let seatAt = null;
    // How what was given for it reads (#readAs): as workAhead read it, or, for a block no
    // work was done ahead for (a node that does none, a run it does none for), read here,
    // when the block is one this node remembers or one it has just refused. `reader`: the
    // reading of the block being judged, set before it is judged, while its parent is the tip.
    let reader = null;
    let readNow = null;
    const reading = (deep) => {
      if (reader === null) return { seated: false, bound: false, exact: false, why: null, late: false, bare: false };
      if (readNow === null || (deep && !readNow.deep)) readNow = reader(deep);
      return readNow;
    };
    const undo = (reason, height) => {
      // The block that was refused is remembered (#remember): it gets no work ahead again,
      // and given once more as what its header names it is refused from memory, not judged.
      // Only where the refusal is a verdict on what the header names (#readAs):
      // any verdict, where every part given is the header's; a verdict of the share DAG (on
      // the header's parts, the shares, the seats: made before the body is looked at), where
      // all of those are the header's, whatever the body is. Not one the clock makes, which
      // is another later. A peer that gives something else under an honest block's header,
      // or a check that could not be made, leaves that block as it was.
      if (last !== null && run instanceof HeaderRun && Buffer.isBuffer(run.chain[skip + height - start - 1]?.id)) {
        this.#remember(run.chain[skip + height - start - 1].id, reading, reason, atDag, judged, seatAt);
      }
      this.#loadState(decodeState(was.state));
      this.work = was.work;
      try {
        if (over) {
          this.store = was.store;
          this.store.unstage();
          this.index = was.index;
        } else {
          for (const key of added) this.index.delete(key);
          if (wrote) {
            for (const h of this.store.states()) if (h > start) this.store.dropState(h);
            this.store.dropFrom(start + 1);
          }
        }
      } catch (e) {
        this.store = was.store;
        this.halted = `qr_node_store:${e.message}`;
        return failAt('node_halted', height);
      }
      return failAt(reason, height);
    };
    // A node that stops in the middle leaves no staged chain behind: its store is its own
    // again, and the staged folder is gone.
    const leave = () => {
      if (!over) return;
      this.store = was.store;
      this.index = was.index;
      try {
        this.store.unstage();
      } catch {
        // The node has stopped already; the folder is cleared when it is next opened.
      }
    };
    if (over) {
      // The other chain is built beside the node's own, from the state before any block.
      try {
        this.store = was.store.stage();
      } catch (e) {
        this.store = was.store;
        this.halted = `qr_node_store:${e.message}`;
        return failAt('node_halted', 1);
      }
      this.#loadFresh();
      this.index = new Map([[hex(this.genesis.id), 0]]);
    }
    let pruned = 0;
    // What the run's blocks commit and seat, for the seats they cut (#seatsBack): the seats of
    // the block before the last SHARE_VALID_BLOCKS of them, and those blocks. A seat cut
    // further back builds on a block no share may build on once the run is taken.
    const cuts = { seated: over ? [] : this.seatList(), run: [] };
    for (let i = 0; i < count; i++) {
      const height = start + 1 + i;
      let got;
      last = null;
      atDag = false;
      judged = false;
      seatAt = null;
      reader = null;
      readNow = null;
      try {
        got = fetch(height);
      } catch {
        return undo('sync_fetch', height);
      }
      last = got;
      const parts = ['coinbase', 'template', 'shares', 'seats', 'next', 'body'];
      if (got === null || typeof got !== 'object' || Object.keys(got).length !== parts.length || !parts.every((k) => Object.hasOwn(got, k)) || got.body === null || typeof got.body !== 'object' || !Array.isArray(got.body.items)) {
        return undo('malformed:sync_block', height);
      }
      const listed = nextListFault(got);
      if (listed) return undo(listed, height);
      if (got.body.deliveryRoot !== undefined) return undo('delivery_pruned', height);
      const bare = got.body.proofRoot !== undefined;
      if (bare && !proofsPrunable(height, top)) return undo('proofs_pruned_early', height);
      // A thousand headers are no cover when they cost next to nothing: the chain must show
      // the work this node asks for, and no less than the most it has seen headers show.
      if (bare && total < this.minPrunedWork) return undo('pruned_work_floor', height);
      if (bare && total < known) return undo('pruned_work_behind', height);
      // This block's place in the run: its header, and what the header check made of it.
      const header = run.headers[skip + i];
      const checked = run.chain[skip + i];
      // A block this node refused before, given again and read as what its header names
      // (workAhead): refused for the same reason, and not judged again (#refusedAhead).
      // (The seats given are the ones the template names, before one of them is hashed.)
      const unnamed = seatsNamed(got.seats, got.template?.seatRoot);
      if (unnamed !== null) return undo(unnamed, height);
      const onto = this.tip.id;
      reader = (deep) => {
        if (this.#bound.has(got) || (!deep && this.#seated.has(got))) return { seated: true, bound: this.#bound.has(got), exact: this.#bound.has(got), why: null, late: false, bare, deep: true, named: true, whole: got.seats.length };
        const read = this.#readAs(got, header, () => this.#known(onto), true, null, deep);
        if (read.seated) this.#seated.add(got);
        if (read.bound) this.#bound.add(got);
        return read;
      };
      // A block is held to its header before it is judged: every part given for it is read
      // as what the header names, at no hash and no proof check (#readAs, as a block on a
      // branch is before it is held), and one that is not is refused for that. So nothing
      // a peer puts under a header that is not the block's own is judged: no proof of it
      // is checked and no seat hashed.
      const held = reading(true);
      if (!held.bound && held.why !== null) return undo(held.why, height);
      if (this.#noAhead.has(hex(checked.id))) {
        const reason = this.#remembered(checked.id, reading);
        if (reason !== null) return undo(reason, height);
      }
      const shareBlock = { header, coinbase: got.coinbase, template: got.template, shares: got.shares, seats: got.seats, next: got.next };
      let applied;
      let coinbase;
      let body;
      try {
        coinbase = encodeCoinbase(got.coinbase);
        if (bare) {
          // The node's own copy of what such a body holds: cores, ciphertexts, the proof root.
          body = { items: got.body.items.map((item) => ({ kind: item?.kind, core: item?.core, cts: item?.cts, ...(item?.proof === undefined ? {} : { proof: item.proof }) })), proofRoot: got.body.proofRoot };
          applied = this.#applyPruned(shareBlock, body);
        } else {
          const txs = blockTxs(got.body, this.proofFromWire);
          body = blockBody(txs, this.proofWire);
          applied = this.#apply({ ...shareBlock, txs });
        }
        atDag = applied.ok !== true && this.payout.refusedAt === 'dag';
        judged = applied.ok !== true;
        seatAt = atDag ? { stage: this.payout.dag.stage, index: applied.index } : null;
      } catch (e) {
        applied = { ok: false, reason: `malformed:${e.message}` };
      }
      if (this.halted) {
        leave();
        return failAt('node_halted', height);
      }
      if (applied.ok && !applied.id.equals(checked.id)) applied = { ok: false, reason: 'block_id' };
      if (!applied.ok) return undo(applied.reason, height);
      try {
        this.work += blockWork(checked.bits);
        wrote = true;
        // A block taken without its proofs is marked so: no proof of it was checked here, so
        // this node serves no wallet a scan-only body of it (serveScan).
        this.store.putBlock(height, { id: applied.id, header, coinbase, template: got.template, shares: got.shares, seats: got.seats, next: got.next, work: this.work, credits: creditsOf(applied), ...(bare ? { bare: true } : {}) }, body);
        if (bare) {
          pruned += 1;
          if (this.store.prunedTo() === height - 1) this.store.setPrunedTo(height);
        }
        this.#snapshot();
        const key = hex(applied.id);
        this.index.set(key, height);
        added.push(key);
        cuts.run.push({ shares: got.shares, seats: got.seats });
        if (cuts.run.length > SHARE_VALID_BLOCKS) cuts.seated = cuts.run.shift().seats;
        // (While a chain is taken from genesis the index is its own, and is kept short.)
        if (over && this.index.size > REORG_MAX_DEPTH + 1) this.index.delete(this.index.keys().next().value);
      } catch (e) {
        leave();
        this.halted = `qr_node_store:${e.message}`;
        return failAt('node_halted', height);
      }
    }
    let left = 0;
    try {
      if (over) {
        // Every block held: the checked chain takes the place of the node's own, in one step.
        const next = this.store;
        this.store = was.store;
        left = this.store.height();
        this.store.adopt(next);
      }
      while (this.index.size > REORG_MAX_DEPTH + 1) this.index.delete(this.index.keys().next().value);
      this.#trimSide();
      // What the mempool held is offered to the ledger as it now stands. The transactions of
      // a chain given up from genesis are not read back: their senders send them again.
      if (over) this.mempool.afterReorg();
      else this.mempool.afterBlock();
      this.shares.refresh();
      this.#seatsBack(cuts.seated, cuts.run);
    } catch (e) {
      this.store = was.store;
      this.halted = `qr_node_store:${e.message}`;
      return failAt('node_halted', top);
    }
    const done = { ok: true, height: start + count, pruned, whole: count - pruned, ...(take === undefined ? {} : { more: ahead - count }) };
    // The blocks it took whole that are already 1,000 below the tip it reached.
    this.#pruneSome(count);
    return over ? { ...done, left } : done;
  }

  // The seats blocks applied on the tip cut (their window held fewer, so they did not commit
  // them) go back to the share pool, to be seated again while a block may still commit them
  // (C-1005, SY-28 A item 4; Pool Share Auditor round 6 P3-1, round 7 P3-2): a block taken on
  // the tip, the blocks of a sync, the blocks of a branch a reorg takes. `seated`: the seats
  // of the block they build on; `blocks`: those blocks in order ({ shares, seats }). Called
  // once the chain stands where they left it: the pool holds only what the DAG takes there,
  // so a seat a later block of them committed, or one too old for the next block, is not
  // held, as for any share the pool is given.
  #seatsBack(seated, blocks) {
    let before = seated;
    for (const block of blocks) {
      const committed = new Set(block.shares.map((w) => hex(headerId(w.header))));
      for (const w of before) if (!committed.has(hex(headerId(w.header)))) this.shares.add(w, 0);
      before = block.seats;
    }
  }

  // A block through the payout, into ledger, share DAG and payout: its result, or a refusal.
  // `pruned` ({ body }) stands for the transactions of a body without proofs.
  #apply(block, pruned = null) {
    const fail = (reason) => ({ ok: false, reason, index: -1 });
    const { txs, ...shareBlock } = block;
    let applied;
    try {
      applied = this.payout.applyBlock(txs, shareBlock, pruned);
    } catch (e) {
      // The payout marks a fault after it began to commit; before that nothing has changed.
      if (e.message !== 'qr_payout_state') return fail(`malformed:${e.message}`);
      this.halted = e.message;
      return fail('node_halted');
    }
    return applied;
  }

  // The Public Supply Audit of this node's own chain (whitepaper section 6; R69, Owner ruling
  // SY-4 B: a replay, nothing committed in a block): the chain replayed from genesis to the tip
  // by a ledger, share DAG and payout of its own, every block checked against the supply rules,
  // and the figures published as plain fields with the status ('verified' when every proof was
  // checked again; 'unproven' when every block passed but some stored bodies had dropped their
  // proofs, with the heights checked and not in proofsChecked and proofsUnchecked; 'mismatch'
  // with the block and the figure that broke a rule; 'pending' with a reason when a stored block
  // could not be read, or the replay could not judge it: no_verdict, the fixed reason alone, never
  // which refusal it was).
  //
  // It is for the node's operator and tools alone: no peer message asks for it and the node never
  // serves it. Its cost is a replay, the proofs still held and share hashes included, so it runs
  // in slices of at most sliceMs and lets the node's other work go on between them, and it stops
  // as pending when it has run budgetMs in all (reason time_budget) or the heap has grown by more
  // than memoryBytes (reason memory_budget; memory() reads the heap). A replay stopped short of
  // the tip (on a budget, or on a block it could not read) is kept: the next call goes on from
  // where this one stopped, unless the chain no longer holds the block it reached, when a new one
  // starts from genesis. A replay that reached the tip, or ended on a broken rule, is let go once
  // its result is made: the node keeps that result alone, with the tip it was made at, and a call
  // at that tip gives it at once, with no block read. A call at any other tip replays again.
  async supplyAudit({ sliceMs = 20, budgetMs = 60_000, memoryBytes = 1024 * 1024 * 1024, memory = () => process.memoryUsage().heapUsed } = {}) {
    if (this.network.name === null) throw new Error('qr_node_network_name');
    // A copy of a result each time: what a caller does to one is not in the next.
    const copy = (out) => ({ ...out, proofsChecked: out.proofsChecked.map((run) => [...run]), proofsUnchecked: out.proofsUnchecked.map((run) => [...run]) });
    const done = this.#supplyDone;
    if (done !== null && done.height === this.height && done.tip === hex(this.tip.id)) return copy(done.out);
    this.#supplyDone = null;
    const fetch = (h) => this.block(h);
    // A replay goes on only while the chain still holds the block it reached (replayHolds, the
    // rule the tool goes on by too). One a broken rule ended is never kept: it is replayed again.
    // The kept replay; else this call's own, when another call let the kept one go meanwhile;
    // else a new one from genesis. A failed read of the block it reached tells nothing of the
    // chain: the replay is kept, and the audit is pending on that block (fetch_failed).
    let unread = false;
    const current = (mine) => {
      const kept = this.#supply;
      let s = kept;
      let held = replayHolds(kept, this.height, fetch);
      if (held === false && kept !== mine) {
        s = mine;
        held = replayHolds(mine, this.height, fetch);
      }
      if (held === false) s = supplyReplay(this.network);
      unread = held === null;
      this.#supply = s;
      return s;
    };
    const started = Date.now();
    const heap = memory();
    let s = current(null);
    let slice = Date.now();
    let r = unread ? s.pending('fetch_failed') : null;
    while (r === null && s.height < this.height) {
      r = s.step(fetch);
      if (r !== null || Date.now() - slice < sliceMs) continue;
      if (Date.now() - started >= budgetMs) r = s.pending('time_budget');
      else if (memory() - heap > memoryBytes) r = s.pending('memory_budget');
      else {
        await new Promise((resolve) => setImmediate(resolve));
        slice = Date.now();
        s = current(s);
        if (unread) r = s.pending('fetch_failed');
      }
    }
    r ??= s.result();
    const out = { ...supplyHeader(this.network), status: r.status, height: r.height, tip: r.tip, ...r.fields, proofsChecked: r.proofsChecked, proofsUnchecked: r.proofsUnchecked, ...(r.status === 'mismatch' ? { at: r.at, check: r.check } : {}), ...(r.status === 'pending' ? { reason: r.reason } : {}) };
    if (r.status === 'pending') return out;
    // Done: the replay is let go, and its result kept for this tip.
    if (this.#supply === s) this.#supply = null;
    this.#supplyDone = { height: this.height, tip: hex(this.tip.id), out: copy(out) };
    return out;
  }

  // Whether a supply audit replay is held for a later supplyAudit call: true only while one is
  // stopped short of the tip. Read only.
  get supplyReplayKept() {
    return this.#supply !== null;
  }

  // The stored block at `height`: { id, header, coinbase, template, shares, seats, next, body }, a copy of
  // the node's own. Its body is whole, or without its proofs once it is 1,000 blocks below the
  // tip and was pruned.
  block(height) {
    if (!Number.isSafeInteger(height) || height < 1 || height > this.height) throw new Error('qr_node_height');
    // (The mark of a block taken without its proofs is this node's own record, not the block's.)
    const { bare, ...head } = this.store.head(height);
    return { ...head, body: this.store.body(height) };
  }

  // What the header at `height` commits to besides the body's own tiers (block.js bodyRoot).
  stateOf(height) {
    const { template, coinbase } = this.block(height);
    const { noteRoot, claimRoot, lockRoot, nullifiers, claimNullifiers, bytes, dagRoot, nextRoot, seatRoot } = template;
    return { noteRoot, claimRoot, lockRoot, nullifiers, claimNullifiers, bytes, dagRoot, nextRoot, seatRoot, coinbase: coinbaseDigest(decodeCoinbase(coinbase)) };
  }

  // May this body stand for the block at `height`? It belongs to that block's header, and it
  // is whole unless the block is 1,000 blocks below the tip (owner ruling C-831 card B).
  checkBody(height, body) {
    if (!Number.isSafeInteger(height) || height < 1 || height > this.height) return { ok: false, reason: 'body_height' };
    return bodyAllowed(this.block(height).header, body, this.stateOf(height), height, this.height);
  }

  // The pruning job: drop the proofs of every block 1,000 blocks or more below the tip, and
  // keep their root. Returns how many blocks were pruned. No newer block is touched. It looks
  // at `most` blocks at most (all that may go, when not given) and can be run again at any
  // time: the store's mark says how far it got, a body is written in its pruned form before
  // the mark passes it, and a body already in that form is left as it is.
  pruneProofs(most = Infinity) {
    // (A node that keeps its proofs drops none, whoever asks: keepProofs.)
    if (this.keepProofs) return 0;
    let pruned = 0;
    let seen = 0;
    // The store remembers how far the job got: every body up to there is done.
    for (let height = this.store.prunedTo() + 1; seen < most && height <= this.height && proofsPrunable(height, this.height); height++, seen++) {
      const body = this.store.body(height);
      if (body.proofRoot === undefined) {
        this.store.putBody(height, pruneProofs(body));
        pruned += 1;
      }
      this.store.setPrunedTo(height);
    }
    return pruned;
  }

  // The job run by the node itself (owner order C-1194): once the chain stands where a block,
  // a branch or a sync left it, and when the node opens. Never in the middle of one of those:
  // while a branch or a sync may still be undone the tip is not yet the tip. `moved`: how many
  // blocks the tip just moved by. Pruning is housekeeping, not a rule of the chain: a store
  // that cannot read or write a body now does not stop the node. What went wrong is kept in
  // pruneFault and the job tries again from the same block the next time.
  #pruneSome(moved = 0) {
    if (this.halted || this.keepProofs) return;
    try {
      this.pruneProofs(PRUNE_STEP + moved);
      this.pruneFault = null;
    } catch (e) {
      this.pruneFault = `qr_node_prune:${e?.message ?? e}`;
    }
  }
}
