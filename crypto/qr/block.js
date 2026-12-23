// Quantum-resistant coin rules: the block header and what it commits to (whitepaper section 2).
//
// The header is 128 bytes, little-endian, with the timestamp, target and nonce where the v12
// header has them:
//   0   4  version (1)
//   4  48  previous block's hash
//  52  48  body root
// 100   8  timestamp, Unix milliseconds
// 108   4  bits, the difficulty target
// 112   8  nonce (its high byte, offset 119, is the committed share tier)
// 120   8  reserved, zero
//
// The body root is one hash over: the root of the block's cores, the root of its delivery
// ciphertexts and the root of its proofs (three separate roots), the ledger's note, claim and
// lock tree roots after the block, the share DAG root, the coinbase digest, a reserved
// block-proof slot (zero; ruling Q12), the next-body root (R163, Owner ruling SY-12 A: the
// transactions the next block must hold), the seat root (R163, Owner ruling SY-15 A: the shares
// the next block must commit) and three counts. Because each tier has its own root, a
// node that has dropped a block's proofs, or its ciphertexts too, still checks what it kept
// against the header, and a wallet's scan-only body (no proofs) checks the same way.
import { H, DIGEST_LEN, need48, u64le } from './suite.js';
import { encodeCore, decodeCore, QTX_CORE_LEN, txDigest } from './tx.js';
import { QLOCK_KIND, encodeLockCore, decodeLockCore, lockTxDigest } from './lock.js';
import { QBATCH_KIND, batchDigest } from './batch.js';
import { QCLAIM_KIND, encodeClaimCore, decodeClaimCore, claimTxDigest } from './dins.js';
import { QRESERVE_KIND, encodeReserveCore, decodeReserveCore, reserveTxDigest } from './reserve_tx.js';
import { emptyRoot, NoteTree } from './tree.js';
import { bookId, genesisTimeMs, DELIVERY_CT_BYTES, MAX_FRESH_BLOCK_BYTES, SHE_ASSET, RHO_PER_SHE } from './params.js';
import { decodePayCode } from './pay_code.js';
import { sealNote } from './note_seal.js';
import { noteCommit } from './note.js';

export const QHEADER_LEN = 128;
export const QHEADER_VERSION = 1;
// A block's proofs may be dropped once it is this many blocks below the tip: 1,000 blocks, about
// 25 hours at 90 s blocks (owner ruling C-831 card B).
export const PROOF_PRUNE_DEPTH = 1000;
export const proofsPrunable = (height, tip) => tip - height >= PROOF_PRUNE_DEPTH;

const ZERO = Buffer.alloc(DIGEST_LEN);

export function encodeHeader({ version, prev, bodyRoot: root, timeMs, bits, nonce }) {
  if (version !== QHEADER_VERSION) throw new Error('qr_header_version');
  if (!Number.isInteger(bits) || bits < 0 || bits > 0xffffffff) throw new Error('qr_header_bits');
  const b = Buffer.alloc(QHEADER_LEN);
  b.writeUInt32LE(version, 0);
  need48(prev, 'prev').copy(b, 4);
  need48(root, 'body_root').copy(b, 52);
  u64le(timeMs, 'time').copy(b, 100);
  b.writeUInt32LE(bits, 108);
  u64le(nonce, 'nonce').copy(b, 112);
  return b;
}

export function decodeHeader(bytes) {
  if (!Buffer.isBuffer(bytes) || bytes.length !== QHEADER_LEN) throw new Error('qr_header_len');
  if (bytes.readUInt32LE(0) !== QHEADER_VERSION) throw new Error('qr_header_version');
  if (!bytes.subarray(120).equals(Buffer.alloc(8))) throw new Error('qr_header_reserved');
  return {
    version: QHEADER_VERSION,
    prev: Buffer.from(bytes.subarray(4, 52)),
    bodyRoot: Buffer.from(bytes.subarray(52, 100)),
    timeMs: bytes.readBigUInt64LE(100),
    bits: bytes.readUInt32LE(108),
    nonce: bytes.readBigUInt64LE(112),
  };
}

// The difficulty alone, of a header that was decoded before.
export const headerBits = (bytes) => bytes.readUInt32LE(108);

// The hash the next header names as its previous block. (Proof of work is the ShearHash of the
// same 128 bytes; it is not part of the coin rules.)
export function headerId(bytes) {
  decodeHeader(bytes);
  return H('header', bytes);
}

const KIND = { spend: 0, [QLOCK_KIND]: 1, [QBATCH_KIND]: 2, [QCLAIM_KIND]: 3, [QRESERVE_KIND]: 4 };

// An item's ciphertexts are whole: exactly `count` of them, each of the one length a delivery
// ciphertext has. The delivery leaf hashes them in a row with nothing between, so only whole
// ciphertexts of a fixed count give one leaf for one list: the same bytes cut at other places
// are not an item.
function wholeCts(cts, count) {
  if (!Array.isArray(cts) || cts.length !== count || cts.some((c) => !Buffer.isBuffer(c) || c.length !== DELIVERY_CT_BYTES)) throw new Error('qr_body_cts');
  return cts;
}

// A block's transactions as the three tiers of each: { kind, core, cts, proof }. A batch is one
// item: its spends' cores in order, their ciphertexts in order, one proof.
// proofWire(proof) gives a proof's wire bytes; a proof is a byte string unless told otherwise.
export function blockBody(txs, proofWire = (p) => p) {
  const items = txs.map((tx) => {
    const kind = tx.kind ?? 'spend';
    if (!Object.hasOwn(KIND, kind)) throw new Error('qr_tx_kind');
    const proof = proofWire(tx.proof);
    if (!Buffer.isBuffer(proof)) throw new Error('qr_body_proof');
    if (kind === QBATCH_KIND) {
      if (!Array.isArray(tx.txs) || tx.txs.length < 1) throw new Error('qr_body_batch');
      return { kind: KIND[kind], core: Buffer.concat(tx.txs.map(encodeCore)), cts: tx.txs.flatMap((t) => [...wholeCts(t?.cts, 2)]), proof };
    }
    if (kind === QCLAIM_KIND) return { kind: KIND[kind], core: encodeClaimCore(tx), cts: wholeCts([tx.ct], 1), proof };
    if (kind === QRESERVE_KIND) return { kind: KIND[kind], core: encodeReserveCore(tx), cts: wholeCts([tx.ct], 1), proof };
    return { kind: KIND[kind], core: kind === QLOCK_KIND ? encodeLockCore(tx) : encodeCore(tx), cts: [...wholeCts(tx.cts, 2)], proof };
  });
  return { items };
}

// A whole body's transactions again, as a ledger takes them: blockBody(blockTxs(body)) is the
// body. proofFromWire(bytes) gives a proof back from its wire bytes (the bytes themselves for a
// real proof). A body that has dropped a tier has no transactions to give.
const KIND_NAME = Object.fromEntries(Object.entries(KIND).map(([k, v]) => [v, k]));
function itemTx(item, proof) {
  if (item === null || typeof item !== 'object' || !Buffer.isBuffer(item.core)) throw new Error('qr_body_item');
  const kind = KIND_NAME[item.kind];
  const one = (n) => {
    wholeCts(item.cts, n);
  };
  if (kind === 'spend') return one(2) ?? { ...decodeCore(item.core), cts: [...item.cts], ...proof };
  if (kind === QLOCK_KIND) return one(2) ?? { ...decodeLockCore(item.core), cts: [...item.cts], ...proof };
  if (kind === QCLAIM_KIND) return one(1) ?? { ...decodeClaimCore(item.core), ct: item.cts[0], ...proof };
  if (kind === QRESERVE_KIND) return one(1) ?? { ...decodeReserveCore(item.core), ct: item.cts[0], ...proof };
  if (kind === QBATCH_KIND) {
    const n = item.core.length / QTX_CORE_LEN;
    if (!Number.isInteger(n) || n < 1) throw new Error('qr_body_batch');
    one(2 * n);
    const txs = Array.from({ length: n }, (_, i) => ({ ...decodeCore(item.core.subarray(i * QTX_CORE_LEN, (i + 1) * QTX_CORE_LEN)), cts: item.cts.slice(2 * i, 2 * i + 2) }));
    return { kind: QBATCH_KIND, txs, ...proof };
  }
  throw new Error('qr_tx_kind');
}
export function blockTxs(body, proofFromWire = (p) => p) {
  if (!body || !Array.isArray(body.items) || body.proofRoot !== undefined || body.deliveryRoot !== undefined) throw new Error('qr_body_pruned');
  return body.items.map((item) => {
    if (!Buffer.isBuffer(item?.proof)) throw new Error('qr_body_pruned');
    return itemTx(item, { proof: proofFromWire(item.proof) });
  });
}

// The transactions of a body that has dropped its proofs and kept their root: the same public
// halves, with no proof. A ledger takes them only through its check for such a body.
export function prunedTxs(body) {
  if (!body || !Array.isArray(body.items) || body.proofRoot === undefined || body.deliveryRoot !== undefined) throw new Error('qr_body_whole');
  return body.items.map((item) => {
    if (item === null || typeof item !== 'object' || item.proof !== undefined) throw new Error('qr_body_tier');
    return itemTx(item, {});
  });
}

// A binary hash tree over a tier's leaves, in block order; an odd node is paired with the empty
// leaf. The root of no leaves is the empty leaf.
function root(leaves) {
  let level = leaves;
  if (level.length === 0) return H('emptyLeaf');
  while (level.length > 1) {
    const next = [];
    for (let i = 0; i < level.length; i += 2) next.push(H('bodyNode', level[i], level[i + 1] ?? H('emptyLeaf')));
    level = next;
  }
  return level[0];
}

// A tier is whole (every item carries it) or dropped (no item carries it and the body holds
// its root). Anything between is refused.
function tier(body, part, kept, leaf) {
  const have = body.items.filter((item) => item[part] !== undefined).length;
  if (kept === undefined && have === body.items.length) return root(body.items.map(leaf));
  if (kept !== undefined && have === 0) return need48(kept, 'tier_root');
  throw new Error('qr_body_tier');
}

export function tierRoots(body) {
  return {
    core: root(body.items.map((item) => H('bodyCore', Buffer.from([item.kind]), item.core))),
    delivery: tier(body, 'cts', body.deliveryRoot, (item) => H('bodyCt', ...item.cts)),
    proof: tier(body, 'proof', body.proofRoot, (item) => H('bodyProof', item.proof)),
  };
}

// Drop a tier and keep its root.
export function pruneProofs(body) {
  return { ...body, items: body.items.map(({ proof, ...rest }) => rest), proofRoot: tierRoots(body).proof };
}
export function pruneDelivery(body) {
  return { ...body, items: body.items.map(({ cts, ...rest }) => rest), deliveryRoot: tierRoots(body).delivery };
}

// The digest that names a transaction in a next-body list: the one its proof is bound to (its
// public half, its ciphertexts and the book), and for a batch the batch's own. Another copy of
// the same transaction under another proof or other ciphertexts has another digest, so a
// block maker cannot hold a copy of its own choosing in its place.
export function itemDigest(tx, book) {
  const kind = tx?.kind ?? 'spend';
  if (kind === 'spend') return txDigest(tx, book);
  if (kind === QLOCK_KIND) return lockTxDigest(tx, book);
  if (kind === QCLAIM_KIND) return claimTxDigest(tx, book);
  if (kind === QRESERVE_KIND) return reserveTxDigest(tx, book);
  if (kind === QBATCH_KIND) return batchDigest(tx.txs, book);
  throw new Error('qr_tx_kind');
}

// The next-body root (R163, Owner ruling SY-12 A, C-947): one hash over the digests of the
// transactions the next block must hold, in the order it must hold them. A block's template
// carries it; the block carries the list itself (`next`). The root of no transactions is the
// genesis block's, so block 1 holds none.
export function nextBodyRoot(digests) {
  if (!Array.isArray(digests)) throw new Error('qr_next_list');
  return H('nextBody', u64le(BigInt(digests.length), 'next'), ...digests.map((d) => need48(d, 'next_digest')));
}
export const NO_NEXT_ROOT = nextBodyRoot([]);

// The seat root (R163, Owner ruling SY-15 A, C-950): one hash over the ids of the shares the next
// block must commit, in ascending order. A block's template carries it; the block carries the
// seat shares themselves (`seats`), and the share DAG holds them to it (share_dag.js
// checkSeats). The root of no seats is the genesis block's, so block 1 commits no share.
export function seatRoot(ids) {
  if (!Array.isArray(ids)) throw new Error('qr_seat_list');
  return H('seats', u64le(BigInt(ids.length), 'seats'), ...ids.map((id) => need48(id, 'seat_id')));
}
export const NO_SEAT_ROOT = seatRoot([]);
// The most transactions a list may name: as many as a fresh block can hold, each with a whole
// delivery ciphertext at the least.
export const MAX_NEXT_ITEMS = Math.floor(MAX_FRESH_BLOCK_BYTES / DELIVERY_CT_BYTES);
// The bytes a list costs its block: one digest for each transaction it names (C-1003, PROT F2).
export const NEXT_DIGEST_BYTES = 48;

// Is a block's list of the transactions it names for the next block (R163) the one its
// template's next-body root is of? null, or the reason it is refused for. Every digest is 48
// bytes, none is named twice, and no list names more than a fresh block can hold.
export function nextListFault(block) {
  const { next, template } = block;
  if (!Array.isArray(next) || next.some((d) => !Buffer.isBuffer(d) || d.length !== NEXT_DIGEST_BYTES)) return 'malformed:next';
  if (next.length > MAX_NEXT_ITEMS || new Set(next.map((d) => d.toString('hex'))).size !== next.length) return 'next_list';
  if (template === null || typeof template !== 'object' || !Buffer.isBuffer(template.nextRoot)) return 'malformed:next_root';
  return nextBodyRoot(next).equals(template.nextRoot) ? null : 'next_list';
}

// state: the ledger's roots and counts after the block and the bytes the block counted
// (QLedger.state()), with the block's share DAG root and coinbase digest, and the next-body
// root and the seat root it commits (none named: the empty lists'). blockProof is reserved and
// must be zero or absent.
export function bodyRoot(body, state) {
  if (!need48(state.blockProof ?? ZERO, 'block_proof').equals(ZERO)) throw new Error('qr_body_reserved');
  // The next-body root is the header's own: a state that names none is no state of a block.
  need48(state.nextRoot, 'next_root');
  need48(state.seatRoot, 'seat_root');
  return bodyRootFrom({ ...bodyTemplate(body, state), dagRoot: state.dagRoot, coinbase: state.coinbase });
}

// What a body root covers besides the share DAG root and the coinbase digest: the three tier
// roots, the ledger's roots after the block, the counts, the bytes the size rules counted
// for the block (owner ruling C-846): the size stands under the header when the proofs are
// gone, the next-body root and the seat root. Every share built on one template carries the
// same values here.
export function bodyTemplate(body, state) {
  const t = tierRoots(body);
  return {
    coreRoot: t.core, deliveryRoot: t.delivery, proofRoot: t.proof,
    noteRoot: state.noteRoot, claimRoot: state.claimRoot, lockRoot: state.lockRoot, nextRoot: state.nextRoot ?? NO_NEXT_ROOT, seatRoot: state.seatRoot ?? NO_SEAT_ROOT,
    items: BigInt(body.items.length), nullifiers: state.nullifiers, claimNullifiers: state.claimNullifiers, bytes: state.bytes,
  };
}

const ROOT_PARTS = ['coreRoot', 'deliveryRoot', 'proofRoot', 'noteRoot', 'claimRoot', 'lockRoot', 'dagRoot', 'coinbase', 'nextRoot', 'seatRoot', 'items', 'nullifiers', 'claimNullifiers', 'bytes'];
// The parts a block's template holds: every part but the coinbase digest.
export const TEMPLATE_KEYS = Object.freeze(ROOT_PARTS.filter((k) => k !== 'coinbase'));

// The body root from its parts: a template (bodyTemplate), the share DAG root and the coinbase
// digest. A share is checked against its header with these alone, without the body.
export function bodyRootFrom(parts) {
  if (parts === null || typeof parts !== 'object' || Object.keys(parts).length !== ROOT_PARTS.length || !ROOT_PARTS.every((k) => Object.hasOwn(parts, k))) throw new Error('qr_body_parts');
  return H(
    'body', need48(parts.coreRoot, 'core_root'), need48(parts.deliveryRoot, 'delivery_root'), need48(parts.proofRoot, 'proof_root'),
    need48(parts.noteRoot, 'note_root'), need48(parts.claimRoot, 'claim_root'), need48(parts.lockRoot, 'lock_root'),
    need48(parts.dagRoot, 'dag_root'), need48(parts.coinbase, 'coinbase'), ZERO, need48(parts.nextRoot, 'next_root'), need48(parts.seatRoot, 'seat_root'),
    u64le(parts.items, 'items'), u64le(parts.nullifiers, 'nullifiers'), u64le(parts.claimNullifiers, 'claim_nullifiers'), u64le(parts.bytes, 'bytes'),
  );
}

// Does this body, whole or pruned, belong to this header?
// { ok: true, proofs, delivery } says which tiers the body still carries.
export function bodyHolds(header, body, state) {
  try {
    if (!decodeHeader(header).bodyRoot.equals(bodyRoot(body, state))) return { ok: false, reason: 'body_root' };
  } catch (e) {
    return { ok: false, reason: `malformed:${e.message}` };
  }
  return { ok: true, proofs: body.proofRoot === undefined, delivery: body.deliveryRoot === undefined };
}

// May a node hold, serve or take this body for the block at `height` when its chain's tip is at
// `tip`? The body must belong to the header, and a tier may be dropped only 1,000 blocks below
// the tip (owner ruling C-831 card B): a newer block is whole or it is refused.
export function bodyAllowed(header, body, state, height, tip) {
  const held = bodyHolds(header, body, state);
  if (!held.ok) return held;
  if (!Number.isSafeInteger(height) || !Number.isSafeInteger(tip) || height < 1 || height > tip) return { ok: false, reason: 'body_height' };
  if (!held.proofs && !proofsPrunable(height, tip)) return { ok: false, reason: 'proofs_pruned_early' };
  if (!held.delivery && !proofsPrunable(height, tip)) return { ok: false, reason: 'delivery_pruned_early' };
  return held;
}

// The one genesis allocation: 144,000 SHE on testnet, for its faucet, sealed to the pay code
// the network is given. The same code always seals the same note, so every node builds one
// header. Mainnet has none (order C-1123 item 8): no SHE exists there before the first block
// is mined, its genesis is that of an empty ledger, and a pay code given to it seals nothing.
// No pay code leaves the ledger empty on any network. The body still names no transaction.
const GENESIS_ALLOC_SHE = Object.freeze({ 'shear-testnet-q1': 144_000n, 'shear-mainnet-q1': 0n });

// The allocation of a network in rho: what its opening note holds, 0 when it has none.
export function genesisAllocRho(name) {
  if (typeof name !== 'string' || !Object.hasOwn(GENESIS_ALLOC_SHE, name)) throw new Error('qr_genesis_alloc');
  return GENESIS_ALLOC_SHE[name] * RHO_PER_SHE;
}

// A network that is ruled to open with no allocation: its genesis is that of an empty ledger.
export function opensEmpty(name) {
  return typeof name === 'string' && Object.hasOwn(GENESIS_ALLOC_SHE, name) && GENESIS_ALLOC_SHE[name] === 0n;
}

export function genesisAllocation(network) {
  const text = network?.genesisPay;
  if (text == null) return null;
  const pay = decodePayCode(text);
  const she = GENESIS_ALLOC_SHE[network.name];
  if (she === undefined) throw new Error('qr_genesis_alloc');
  // No allocation is no note: a note of no value would still be a leaf, and another genesis.
  if (she === 0n) return null;
  const value = she * RHO_PER_SHE;
  const tag = Buffer.concat([Buffer.from([pay.version]), pay.addr, pay.d, pay.xPublic, pay.hqcPublic]);
  const rho = H('genesisRho', tag);
  const r = H('genesisR', tag).subarray(0, 32);
  const ct = sealNote({
    to: { xPublic: pay.xPublic, hqcPublic: pay.hqcPublic },
    value, asset: SHE_ASSET, d: pay.d, r,
    rand: { eph: H('genesisEph', tag).subarray(0, 32), m: H('genesisM', tag).subarray(0, 16), salt: H('genesisSalt', tag).subarray(0, 16) },
  });
  const cm = noteCommit({ value, asset: SHE_ASSET, addr: pay.addr, rho, r });
  return { value, ct, cm, rho, r };
}

// A genesis header from what it is made of: no previous block, the genesis time, the day-0
// bits, and the commitment of the one opening note (null: an empty ledger). All three are
// public, so a node that is given them needs no pay code to know its genesis.
export function genesisHeaderOf({ timeMs, bits, note = null } = {}) {
  if (typeof timeMs !== 'bigint' || !Number.isSafeInteger(bits)) throw new Error('qr_genesis');
  let noteRoot = emptyRoot();
  if (note !== null) {
    const tree = new NoteTree();
    tree.append(need48(note, 'genesis_note'));
    noteRoot = tree.rootAt();
  }
  const state = { noteRoot, claimRoot: emptyRoot(), lockRoot: emptyRoot(), nullifiers: 0n, claimNullifiers: 0n, bytes: 0n, dagRoot: ZERO, coinbase: ZERO, nextRoot: NO_NEXT_ROOT, seatRoot: NO_SEAT_ROOT };
  return encodeHeader({ version: QHEADER_VERSION, prev: ZERO, bodyRoot: bodyRoot(blockBody([]), state), timeMs, bits, nonce: 0n });
}

// The genesis header of a network: its genesis date and difficulty seed, and the allocation
// note when a pay code is set. Throws while the date is not set (params.js).
export function genesisHeader(network) {
  return genesisHeaderOf({ timeMs: genesisTimeMs(network), bits: network.genesisBits, note: genesisAllocation(network)?.cm ?? null });
}

// The book id of a network: its name and its genesis header's hash. Every transaction digest
// carries it, so a proof made for one network or one genesis is not valid on another.
export function genesisBook(network) {
  return bookId(network.name, headerId(genesisHeader(network)));
}

