// Quantum-resistant coin rules: the shared builder kit (honest-builder test rules).
// Wallet code and tests build every transaction here. An honest test never hand-types a
// nullifier, a commitment, an anchor or a fee field. An attack test starts from an honest
// transaction and breaks exactly one named field through attackQTx.
import { randomBytes } from 'node:crypto';
import { H } from './suite.js';
import { blockBytes } from './ledger.js';
import { QR_REGTEST_BOOK, RESERVE_LOCK_UNITS, lockUnitRho, SHE_ASSET, DELIVERY_CT_BYTES, LEVY_CAP_RHO, REPLACE_MIN_RAISE_RHO, REPLACE_MAX } from './params.js';
import { spendSecret, nullifierKey, diversifier, ownerTag, noteCommit, nullifier, outputRho } from './note.js';
import { deliveryKeys, sealNote } from './note_seal.js';
import {
  QCLAIM_KIND, CLAIM_SLOTS, claimKeySecret, claimKeyTag, shareCommit, claimNullifier, claimOutputRho, claimTxDigest,
  claimPublicInputs,
} from './dins.js';
import { publicInputs, txDigest, QTX_INPUTS, QTX_OUTPUTS } from './tx.js';
import {
  QLOCK_KIND, QLOCK_SLOTS, QLOCK_CHANGE_INDEX, lockCommit, lockOutputRho, lockTxDigest, lockPublicInputs,
} from './lock.js';
import { QBATCH_KIND, QBATCH_MIN, QBATCH_MAX, batchDigest, batchPublicInputs } from './batch.js';
import {
  QRESERVE_KIND, QRESERVE_CHOICES, UNIT_HIDDEN, lockLeaf, lockNullifier, reserveRho, ballotTag, reserveTxDigest, reservePublicInputs,
} from './reserve_tx.js';
import { RESERVE_PERIODS, periodReturnRho } from './reserve.js';
import { QHEADER_VERSION, encodeHeader, headerId, bodyRootFrom, seatRoot } from './block.js';
import { tierWork, blockWork, meetsWork, coinbaseDigest, dagRootAfter, shareTopTier } from './share_dag.js';

// A builder is given the prover of its proof shape: (witness, digest) -> proof. None is assumed.
function needProver(prove) {
  if (typeof prove !== 'function') throw new Error('qr_build_prove');
  return prove;
}

export function walletKeys(seed = randomBytes(32)) {
  const sk = spendSecret(seed);
  const nk = nullifierKey(sk);
  return {
    seed,
    sk,
    nk,
    address(index = 0) {
      const d = diversifier(seed, index);
      return { d, addr: ownerTag(nk, d) };
    },
  };
}

// What a receiver's she1 carries (pay_code.js; C-1068): the address `index` of `keys`, its
// diversifier, and the delivery keys of slot `slot` (0, the main code; 1 to 8, private codes:
// PL-5 C). An output that names it as `to` is sealed to it (C-1069).
export function payTo(keys, index = 0, slot = 0) {
  const { d, addr } = keys.address(index);
  const { xPublic, hqcPublic } = deliveryKeys(keys.seed, slot);
  return { addr, d, xPublic, hqcPublic };
}

// The delivery ciphertext of an output note: sealed to `to` when the output names its receiver,
// else opaque bytes (tests that do not read notes).
function deliveryOf(to, out) {
  if (!to) return randomBytes(DELIVERY_CT_BYTES);
  return sealNote({ to, value: out.value, asset: out.asset, d: to.d, r: out.r, memo: to.memo });
}

// A share of `keys` that the chain credits `amount`: the share the miner keeps (its claim key
// secret, the share's own secret, the credit) and the credit a block carries for it.
export function honestShare({ keys, amount, keyIndex = 0, s = randomBytes(32) }) {
  const cks = claimKeySecret(keys.sk, keyIndex);
  return { share: { cks, s, amount }, credit: { commitment: shareCommit(claimKeyTag(cks), s), amount } };
}

// A share as a block's pay statement lists it: `work` units of work under a fresh commitment.
// A share mined through a pool (feeBps, poolKeys) also carries a fresh commitment to the pool's
// claim key, which the miner makes and opens to the pool with the share. The credit is not known
// when the share is made: the blocks whose windows hold it decide it (payout.js).
export function honestMinedShare({ keys, work, keyIndex = 0, feeBps, poolKeys }) {
  const cks = claimKeySecret(keys.sk, keyIndex);
  const s = randomBytes(32);
  const entry = { commitment: shareCommit(claimKeyTag(cks), s), work };
  if (feeBps === undefined) return { share: { cks, s }, entry };
  const poolCks = claimKeySecret(poolKeys.sk, 0);
  const poolS = randomBytes(32);
  return {
    share: { cks, s },
    poolShare: { cks: poolCks, s: poolS },
    entry: { ...entry, feeBps, poolCommitment: shareCommit(claimKeyTag(poolCks), poolS) },
  };
}

// The attack mark for a block's pay statement: one named field broken (or added).
export function attackPay(pay, field, breakIt) {
  return { ...pay, [field]: breakIt(pay[field]) };
}

// A share for the share DAG: a candidate header on `parent` (the DAG's tip unless named) whose
// coinbase carries a fresh commitment of `keys`, the tier, and for a pool share the fee rate
// and a fresh commitment for the pool. The search starts from a fresh random nonce and ends
// when the share hash meets the tier (the block target too, for a block's own header).
// template: what the header's body root covers besides the coinbase (block.js bodyTemplate
// with the candidate's DAG root). `broken` is the attack mark's (attackDagShare).
export function honestDagShare({ dag, keys, keyIndex = 0, tier, feeBps, poolKeys, parent = dag.tip, timeMs = parent.timeMs + 90_000n, template, asBlock = false }, broken = {}) {
  const made = honestMinedShare({ keys, work: tierWork(tier), keyIndex, feeBps, poolKeys });
  const { work: _, ...coinbase } = { ...made.entry, tier, ...broken.coinbase };
  const bits = broken.bits ?? dag.bitsRule(parent, timeMs);
  const target = asBlock ? blockWork(bits) : tierWork(coinbase.tier);
  const bodyRoot = bodyRootFrom({ ...template, coinbase: coinbaseDigest(coinbase) });
  const high = BigInt(broken.nonceTier ?? coinbase.tier) << 56n;
  for (let n = randomBytes(7).readUIntLE(0, 6); ; n += 1) {
    const header = encodeHeader({ version: QHEADER_VERSION, prev: broken.prev ?? parent.id, bodyRoot, timeMs, bits, nonce: high | BigInt(n) });
    const hash = dag.shareHash(header);
    // The attack's miss: the hash misses its target (a block's still meets its tier).
    const found = broken.work === 'unmet' ? !meetsWork(hash, target) && (!asBlock || meetsWork(hash, tierWork(coinbase.tier))) : meetsWork(hash, target);
    if (found) {
      return { share: made.share, poolShare: made.poolShare, id: headerId(header), wire: { header, coinbase, template } };
    }
  }
}

// A block for the share DAG: its own header share, mined to the block target on the tip, the
// shares it commits besides the tip's own header (`shares`, as honestDagShare made them: the
// ones the tip seated, R163 SY-15 A) and the shares it seats for the next block (`seats`), each
// in ascending order of share id. `body` is the block's body template without a DAG root or a
// seat root; the roots are what the rule gives for these shares and seats.
// With `payout` (the chain's QPayout) the template is the one the chain gives for these
// transactions, shares and seats (payout.candidate), as a miner gets it; `body` is not used.
// Either way the block names no list (`next` empty).
export function honestDagBlock({ dag, payout, txs = [], shares = [], seats = [], body, timeMs = dag.tip.timeMs + 90_000n, ...finder }, broken = {}) {
  const sorted = (list) => [...list].sort((a, b) => Buffer.compare(a.id, b.id));
  const wires = sorted(shares).map((s) => s.wire);
  const seatWires = sorted(seats).map((s) => s.wire);
  let template;
  if (payout) {
    const made = payout.candidate(txs, wires, timeMs, [], seatWires);
    if (!made.ok) throw new Error(`qr_build_candidate:${made.reason}`);
    template = made.template;
  } else {
    const ids = [...shares.map((s) => s.id), ...(dag.tipShare ? [dag.tipShare.id] : [])].sort(Buffer.compare);
    template = { ...body, dagRoot: dagRootAfter(dag.root, ids), seatRoot: seatRoot(sorted(seats).map((s) => s.id)) };
  }
  if (broken.dagRoot) template = { ...template, dagRoot: broken.dagRoot };
  if (broken.template) template = broken.template(template);
  const own = honestDagShare({ dag, template, timeMs, asBlock: true, ...finder }, broken);
  return { ...own, block: { ...own.wire, shares: wires, seats: seatWires, next: [] } };
}

// A block for a node: the node's own candidate (the transactions the tip named, the list for
// the block after it, the shares the tip seated, these seats) at `timeMs`, mined by `keys`. The
// block is whole: { header, coinbase, template, shares, seats, txs, next }. A block commits the
// shares its parent seated and no others (R163, SY-15 A): a share given now is seated by this
// block and committed by the next. seats: the shares to seat (as honestDagShare made them).
// pool: seat the shares of the node's share pool, as a miner on a node does, not `seats`.
// Attack marks besides the DAG's: txs (a function of the honest transactions: the block holds
// those, its template made for them), next (a function of the honest list: the block names
// that list), shares (a function of the honest shares: the block commits those) and seats (a
// function of the honest seats: the block seats those, its seat root made for them, unchecked).
export function honestNodeBlock({ node, seats = [], timeMs = node.tip.timeMs + 90_000n, limit, pool = false, ...finder }, broken = {}) {
  if (Object.hasOwn(finder, 'shares')) throw new Error('qr_build_shares_are_seated');
  let made = node.candidate({ timeMs, limit, ...(pool ? {} : { seats: [...seats].sort((a, b) => Buffer.compare(a.id, b.id)).map((s) => s.wire) }) });
  if (!made.ok) throw new Error(`qr_build_candidate:${made.reason}`);
  if (broken.txs || broken.next || broken.shares) {
    const txs = broken.txs ? broken.txs(made.txs) : made.txs;
    const next = broken.next ? broken.next(made.next) : made.next;
    const shares = broken.shares ? broken.shares(made.shares) : made.shares;
    const again = node.payout.candidate(txs, shares, timeMs, next, made.seats);
    if (!again.ok) throw new Error(`qr_build_candidate:${again.reason}`);
    made = { ...made, ...again, txs, next, shares };
  }
  let template = made.template;
  let seatWires = made.seats;
  if (broken.seats) {
    seatWires = broken.seats(made.seats);
    template = { ...template, seatRoot: seatRoot(seatWires.map((s) => headerId(s.header))) };
  }
  if (broken.template) template = broken.template(template);
  const own = honestDagShare({ dag: node.dag, template, timeMs, asBlock: true, ...finder }, broken);
  return { ...own, txs: made.txs, next: made.next, block: { ...own.wire, shares: made.shares, seats: seatWires, txs: made.txs, next: made.next } };
}

// Mine honest blocks on a node until its newest anchor holds every leaf its three trees hold
// now. (Every block may add final credit to the claim tree, so the trees do not stand still.)
// mineBlock() mines and applies one block.
export function settleNode(node, mineBlock) {
  const { ledger } = node;
  const want = { size: ledger.tree.size, claimSize: ledger.claimTree.size, lockSize: ledger.lockTree.size };
  const behind = () => {
    const a = ledger.newestAnchor() ?? { size: -1, claimSize: -1, lockSize: -1 };
    return a.size < want.size || a.claimSize < want.claimSize || a.lockSize < want.lockSize;
  };
  while (behind()) mineBlock();
}

// A miner on a node, the honest way: it mines the node's candidates with `keys` (at the top
// tier unless told otherwise), keeps the secrets of its shares, and collects each share's
// credit when the chain makes it final. `clock` ({ ms }) is a test's node clock, moved to each
// block's time. credits: the final shares, as a claim takes them ({ share, index }).
// `node` and `clock` may be set again, to go on with a node opened anew on the same chain.
// accept(block): how a mined block reaches the node, where that is not the node's own
// acceptBlock (a node with peers takes its miner's blocks through its peer layer).
export function honestNodeMiner({ node: first, keys, clock: firstClock, accept }) {
  const held = new Map();
  const miner = {
    node: first,
    clock: firstClock,
    credits: [],
    mine({ seats = [], tier, timeMs = miner.node.tip.timeMs + 90_000n, ...more } = {}) {
      const { node, clock } = miner;
      if (clock) clock.ms = timeMs;
      const made = honestNodeBlock({ node, keys, seats, timeMs, tier: tier ?? shareTopTier(node.dag.bitsRule(node.tip, timeMs)), ...more });
      const r = accept ? accept(made.block) : node.acceptBlock(made.block);
      if (!r.ok) throw new Error(`qr_build_mine:${r.reason}`);
      held.set(made.wire.coinbase.commitment.toString('hex'), made.share);
      for (const m of r.matured) {
        const share = held.get(m.commitment.toString('hex'));
        if (share) miner.credits.push({ share: { ...share, amount: m.amount }, index: m.index });
      }
      return { ...made, r };
    },
    // Mine until every one of `txs` is in a block (R163: a block names what the next holds, so
    // a transaction sent now is in the block after the next): the block that holds them.
    mineIn(txs, opts = {}) {
      for (let n = 0; n < 3; n++) {
        const mined = miner.mine(opts);
        if (txs.every((tx) => mined.txs.includes(tx))) return mined;
        if (txs.some((tx) => mined.txs.includes(tx))) throw new Error('qr_build_split');
      }
      throw new Error('qr_build_not_mined');
    },
    // Mine until every transaction the node holds now is in a block: the block that holds them
    // (they are named together, so they land together).
    mineHeld(opts = {}) {
      return miner.mineIn(miner.node.mempool.entries.map((e) => e.tx), opts);
    },
    // Where a mined transaction's notes and lock leaves sit: the block result's rows for it.
    placed({ txs, r }, tx) {
      const i = txs.indexOf(tx);
      if (i < 0) throw new Error('qr_build_not_mined');
      return { positions: r.positions[i], lockPositions: r.lockPositions[i] };
    },
    settle() {
      settleNode(miner.node, () => miner.mine());
    },
  };
  return miner;
}

// The attack marks for the share DAG. attackDagShare mines a share (or, with asBlock, a block's
// own header) with exactly one named thing off the rule: a coinbase field (commitment, tier,
// feeBps, poolCommitment), bits, prev, nonceTier (the tier byte of the nonce), work: 'unmet'
// (a hash that misses its target) or, for a block, dagRoot or template (a function of the
// honest template). attackDagWire breaks one named field of a finished share or block.
const COINBASE_FIELDS = ['commitment', 'tier', 'feeBps', 'poolCommitment'];
const brokenAt = (field, value) => (COINBASE_FIELDS.includes(field) ? { coinbase: { [field]: value } } : { [field]: value });
export function attackDagShare(opts, field, value) {
  return honestDagShare(opts, brokenAt(field, value));
}
export function attackDagBlock(opts, field, value) {
  return honestDagBlock(opts, brokenAt(field, value));
}
export function attackNodeBlock(opts, field, value) {
  return honestNodeBlock(opts, brokenAt(field, value));
}
// The attack mark for a header: exactly one named field of it changed (version, prev, bodyRoot,
// timeMs, bits, nonce, reserved), and the header written out again.
export function attackHeader(header, field, breakIt) {
  const out = Buffer.from(header);
  if (field === 'version') out.writeUInt32LE(breakIt(out.readUInt32LE(0)), 0);
  else if (field === 'prev') breakIt(out.subarray(4, 52)).copy(out, 4);
  else if (field === 'bodyRoot') breakIt(out.subarray(52, 100)).copy(out, 52);
  else if (field === 'timeMs') out.writeBigUInt64LE(breakIt(out.readBigUInt64LE(100)), 100);
  else if (field === 'bits') out.writeUInt32LE(breakIt(out.readUInt32LE(108)), 108);
  else if (field === 'nonce') out.writeBigUInt64LE(breakIt(out.readBigUInt64LE(112)), 112);
  else if (field === 'reserved') breakIt(out.subarray(120, 128)).copy(out, 120);
  else throw new Error(`qr_attack_field:${field}`);
  return out;
}
export function attackDagWire(wire, field, breakIt) {
  return { ...wire, [field]: breakIt(wire[field]) };
}

// The attack mark for a block as a peer serves it for a sync (QNode.serve): exactly one named
// thing of it changed. field: a part ('coinbase', 'template', 'shares', 'body'), one
// key of a part ('coinbase.commitment', 'template.noteRoot', 'template.bytes', 'body.proofRoot', 'body.items'),
// or 'core', 'cts' or 'proof' of the body's item `at`.
const SERVED_PARTS = ['coinbase', 'template', 'shares', 'seats', 'next', 'body', 'credits'];
const SERVED_ITEM = ['core', 'cts', 'proof'];
export function attackServed(served, field, breakIt, at = 0) {
  if (SERVED_ITEM.includes(field)) {
    if (!served.body.items[at]) throw new Error('qr_attack_item');
    return { ...served, body: { ...served.body, items: served.body.items.map((item, i) => (i === at ? { ...item, [field]: breakIt(item[field]) } : item)) } };
  }
  const [part, key, ...more] = field.split('.');
  if (!SERVED_PARTS.includes(part) || more.length > 0) throw new Error(`qr_attack_field:${field}`);
  if (key === undefined) return { ...served, [part]: breakIt(served[part]) };
  return { ...served, [part]: { ...served[part], [key]: breakIt(served[part][key]) } };
}

// The book a builder builds for when the call names none: the ledger's own. A builder given a
// ledger of a network can so never build for the developer network by default. Only a call
// with bare trees and no ledger (a circuit test) falls back to regtest's.
const bookOf = (ledger) => ledger?.book ?? QR_REGTEST_BOOK;

// A DINS claim: up to 26 of { share, index } (a credited share at claim-tree position `index`),
// one hidden note to `addr` of their summed credit less the fee. Unused slots are dummies whose
// secrets come from the first real share, so a rebuilt claim shows the same 26 nullifiers.
// noteAsset and noteValue are for attack tests only: an honest claim mints SHE of exactly the
// credit less the fee.
// r: the note blind, drawn at random unless a vector fixes it.
export function honestQClaim({ ledger, claimTree = ledger.claimTree, book = bookOf(ledger), anchorSize, shares, addr, to, fee, ct, r = randomBytes(32), noteAsset = SHE_ASSET, noteValue, prove }) {
  needProver(prove);
  if (!Array.isArray(shares) || shares.length < 1 || shares.length > CLAIM_SLOTS) throw new Error('qr_build_claim');
  if (new Set(shares.map((x) => x.index)).size !== shares.length) throw new Error('qr_build_claim_repeat');
  // A claim names the claim tree as the last block left it: a share is claimed one block on.
  if (anchorSize === undefined) anchorSize = ledger ? ledger.freshAnchor().claimSize : claimTree.size;
  if (shares.some(({ index }) => index >= anchorSize)) throw new Error('qr_build_unanchored');
  const slots = shares.map(({ share, index }) => ({ ...share, index, siblings: claimTree.pathAt(index, anchorSize) }));
  const first = claimNullifier(slots[0].cks, slots[0].s);
  for (let j = slots.length; j < CLAIM_SLOTS; j++) {
    const part = (k) => H('dummy', slots[0].cks, first, Buffer.from([2 * j + k]));
    slots.push({ dummy: true, cks: part(0), s: part(1).subarray(0, 32), amount: 0n });
  }
  const nfs = slots.map((w) => claimNullifier(w.cks, w.s));
  const total = slots.reduce((sum, w) => sum + w.amount, 0n);
  const output = { addr, value: noteValue ?? total - fee, asset: noteAsset, r };
  if (output.value < 0n) throw new Error('qr_build_claim_funds');
  const note = { ...output, rho: claimOutputRho(nfs) };
  const tx = {
    kind: QCLAIM_KIND,
    anchor: claimTree.rootAt(anchorSize),
    nfs,
    cm: noteCommit(note),
    fee,
    // The note's delivery ciphertext; opaque to the coin rules.
    ct: ct ?? deliveryOf(to, output),
  };
  const witness = { slots, output };
  tx.proof = prove(witness, claimTxDigest(tx, book));
  return { tx, witness, note };
}

// Blocks until every note and every credited share is under an anchor the next block may use.
function anchorsBehind(ledger) {
  const a = ledger.newestAnchor() ?? { size: -1, claimSize: -1, lockSize: -1 };
  return a.size < ledger.tree.size || a.claimSize < ledger.claimTree.size || a.lockSize < ledger.lockTree.size;
}
export function settleLedger(ledger) {
  while (anchorsBehind(ledger)) if (!ledger.applyBlock([]).ok) throw new Error('qr_build_settle');
}

// How a wallet comes to hold notes on a ledger, the honest way: it mines. One share is credited
// per wanted note, the shares are anchored, each is claimed into one note of exactly `value`
// (the claim pays `fee`), and the notes are anchored. The ledger needs a claim verifier.
// Returns the spendable coins: { keys, note, index }.
export function honestFunding({ ledger, keys, values, addressIndex = 0, fee = 1n, book = bookOf(ledger), prove }) {
  needProver(prove);
  const made = values.map((value) => honestShare({ keys, amount: value + fee }));
  const paid = ledger.applyBlock([], made.map((m) => m.credit));
  if (!paid.ok) throw new Error(`qr_build_funding:${paid.reason}`);
  settleLedger(ledger);
  const { d, addr } = keys.address(addressIndex);
  const claims = made.map((m, i) => honestQClaim({ ledger, book, shares: [{ share: m.share, index: paid.credits[i] }], addr, fee, prove }));
  // As many claims a block as the ledger's size limit lets in.
  const coins = [];
  for (let at = 0; at < claims.length;) {
    const limit = ledger.blockBytesLimit();
    let n = 1;
    while (at + n < claims.length && blockBytes(claims.slice(at, at + n + 1).map((c) => c.tx), ledger.proofBytes) <= limit) n += 1;
    const part = claims.slice(at, at + n);
    const mined = ledger.applyBlock(part.map((c) => c.tx));
    if (!mined.ok) throw new Error(`qr_build_funding:${mined.reason}`);
    part.forEach((c, i) => coins.push({ keys, note: { ...c.note, d }, index: mined.positions[i][0] }));
    at += n;
  }
  settleLedger(ledger);
  return coins;
}

// A note as a claim mints it, for a bare tree with no ledger (the circuit exporter and its
// tests): the same fields and the same rho rule, with nullifiers no claim showed.
// `asset` is SHE; an attack test may make a note of another asset to try to spend it as SHE.
export function honestClaimedNote({ keys, value, addressIndex = 0, r = randomBytes(32), asset = SHE_ASSET }) {
  const { d, addr } = keys.address(addressIndex);
  const rho = claimOutputRho(Array.from({ length: CLAIM_SLOTS }, () => H('claimNf', randomBytes(48), randomBytes(32))));
  return { note: { value, asset, addr, d, rho, r }, cm: noteCommit({ value, asset, addr, rho, r }) };
}

const WITNESS_FIELDS_INPUT = ['sk', 'd', 'value', 'asset', 'rho', 'r', 'index', 'siblings', 'dummy'];

// The dummy that fills the second input. Its secrets come from the wallet's spend secret and the
// real input's nullifier, so a rebuilt or replaced spend shows the same two nullifiers
// (whitepaper lines 85, 105 and 133), and no one else can compute them.
function dummyInput(sk, realNf) {
  const part = (j) => H('dummy', sk, realNf, Buffer.from([j]));
  return { dummy: true, sk: part(0), d: part(1), value: 0n, asset: SHE_ASSET, rho: part(2), r: part(3).subarray(0, 32) };
}

// inputs: up to two of { keys, note, index } (a note the wallet owns at tree position `index`).
// outputs: exactly two of { addr, value }. The anchor is the tree root at `anchorSize` leaves.
// ledger: the node's ledger; the anchor is then the newest one the next block may use. `tree`
// alone (no ledger) is for the circuit exporter, which has no chain.
// book: the network the transaction is for; tests and the developer network use the regtest book.
// Returns the transaction, the witness, and the two output notes for their receivers.
// The input side of every transaction shape: the anchor, the input witnesses (a dummy fills the
// second slot) and the two nullifiers.
function honestInputs({ ledger, tree, anchorSize, inputs }) {
  // At least one real input: a transaction must pay the levy, and the dummy is derived from it.
  if (inputs.length < 1 || inputs.length > QTX_INPUTS) throw new Error('qr_build_inputs');
  if (anchorSize === undefined) anchorSize = ledger ? (ledger.newestAnchor() ?? { size: 0 }).size : tree.size;
  // A note is spendable once the anchor holds it: 9 to 16 blocks after it is mined.
  if (inputs.some(({ index }) => index >= anchorSize)) throw new Error('qr_build_unanchored');
  const anchor = tree.rootAt(anchorSize);
  const win = inputs.map(({ keys, note, index }) => ({
    sk: keys.sk,
    d: note.d,
    value: note.value,
    asset: note.asset,
    rho: note.rho,
    r: note.r,
    index,
    siblings: tree.pathAt(index, anchorSize),
  }));
  if (win.length < QTX_INPUTS) win.push(dummyInput(win[0].sk, nullifier(nullifierKey(win[0].sk), win[0].rho)));
  const nfs = win.map((w) => nullifier(nullifierKey(w.sk), w.rho));
  return { anchor, win, nfs };
}

export function honestQTx({ ledger, tree = ledger.tree, book = bookOf(ledger), anchorSize, inputs = [], outputs, fee, cts, prove }) {
  needProver(prove);
  if (!Array.isArray(outputs) || outputs.length !== QTX_OUTPUTS) throw new Error('qr_build_outputs');
  const { anchor, win, nfs } = honestInputs({ ledger, tree, anchorSize, inputs });
  // An output is SHE; an attack test may ask for another asset to try to pay it out of a SHE spend.
  const wout = outputs.map(({ addr, value, asset = SHE_ASSET, r }) => ({ addr, value, asset, r: r ?? randomBytes(32) }));
  const sealed = wout.map((w, i) => deliveryOf(outputs[i].to, w));
  const notes = wout.map((w, i) => ({ ...w, rho: outputRho(nfs[0], nfs[1], i) }));
  const cms = notes.map((n) => noteCommit(n));
  const tx = {
    anchor,
    nfs,
    cms,
    fee,
    // Delivery ciphertexts are opaque to the coin rules: each output's note sealed to its receiver
    // (X25519 plus HQC, C-1069) when the output names it.
    cts: cts ?? sealed,
  };
  const witness = { inputs: win, outputs: wout };
  tx.proof = prove(witness, txDigest(tx, book));
  return { tx, witness, notes };
}

// A replacement of a waiting send (whitepaper section 3; R99), built as the wallet builds it:
// the same inputs, so the same spend tags, dummy included; the same outputs to the same
// addresses for the same amounts, except that the levy rises by `raise` (the minimum,
// REPLACE_MIN_RAISE_RHO, unless the wallet offers more) and the change output
// (index `change`) falls by as much; every output built again with fresh randomness, and a new
// proof. `outputs` and `fee` are the waiting copy's; `replaced`: how many times this send was
// replaced already. The wallet refuses, before anything is sent, a raise under the minimum, a
// fourth replacement, a raise the change cannot pay (or no change at all), and a levy past the
// cap. Returns what honestQTx returns, with the new outputs, fee and count.
export function honestQReplace({ outputs, fee, raise = REPLACE_MIN_RAISE_RHO, change = 1, replaced = 0, ...rest }) {
  if (!Number.isInteger(replaced) || replaced < 0) throw new Error('qr_build_replace_count');
  if (replaced >= REPLACE_MAX) throw new Error('qr_build_replace_limit');
  if (typeof raise !== 'bigint' || raise < REPLACE_MIN_RAISE_RHO) throw new Error('qr_build_replace_raise');
  if (!Array.isArray(outputs) || outputs.length !== QTX_OUTPUTS || !outputs[change]) throw new Error('qr_build_outputs');
  if (outputs[change].value === 0n || outputs[change].value < raise) throw new Error('qr_build_replace_change');
  if (fee + raise > LEVY_CAP_RHO) throw new Error('qr_build_replace_cap');
  const next = outputs.map((o, i) => (i === change ? { ...o, value: o.value - raise } : { ...o }));
  const built = honestQTx({ ...rest, outputs: next, fee: fee + raise });
  return { ...built, outputs: next, fee: fee + raise, replaced: replaced + 1 };
}

// A Reserve lock transaction (shape L1): `locks` locks of exactly one unit each (unit 0 is pi SHE,
// unit 1 is 5.17 SHE), owned by `owner`
// (an owner tag of the wallet), and the rest of the inputs, less the fee, back as one change note
// to `changeAddr`. Real locks fill the first slots; the unused slots are dummies of value 0 under
// the same owner tag, so no one can tell a real slot from an unused one.
// Returns the transaction, the witness, the change note and the real lock notes.
export function honestQLockTx({ ledger, tree = ledger.tree, book = bookOf(ledger), anchorSize, inputs = [], locks, unit = 0, owner, changeAddr, changeTo, changeAsset = SHE_ASSET, fee, cts, prove, slotR, changeR }) {
  needProver(prove);
  if (!Number.isInteger(locks) || locks < 1 || locks > QLOCK_SLOTS) throw new Error('qr_build_locks');
  const unitRho = lockUnitRho(unit);
  const { anchor, win, nfs } = honestInputs({ ledger, tree, anchorSize, inputs });
  const total = win.reduce((s, w) => s + w.value, 0n);
  const changeValue = total - BigInt(locks) * unitRho - fee;
  if (changeValue < 0n) throw new Error('qr_build_lock_funds');
  // slotR: the blinding of the slot whose commitment has `rho` (a wallet's own rule, lock.js
  // lockBlind); changeR: the change note's. Random when not given.
  const slots = Array.from({ length: QLOCK_SLOTS }, (_, j) => ({ value: j < locks ? unitRho : 0n, addr: owner, r: slotR ? slotR(lockOutputRho(nfs[0], nfs[1], j), j) : randomBytes(32) }));
  const slotNotes = slots.map((w, j) => ({ ...w, rho: lockOutputRho(nfs[0], nfs[1], j), slot: j }));
  const change = { addr: changeAddr, value: changeValue, asset: changeAsset, r: changeR ?? randomBytes(32) };
  const changeNote = { ...change, rho: lockOutputRho(nfs[0], nfs[1], QLOCK_CHANGE_INDEX) };
  const tx = {
    kind: QLOCK_KIND,
    anchor,
    nfs,
    lockCms: slotNotes.map((n) => lockCommit(n)),
    changeCm: noteCommit(changeNote),
    fee,
    locks,
    unit,
    // The change note's delivery (sealed to its receiver when named) and the holder's own record
    // of its locks; opaque to the coin rules.
    cts: cts ?? [deliveryOf(changeTo, change), randomBytes(DELIVERY_CT_BYTES)],
  };
  const witness = { inputs: win, slots, change };
  tx.proof = prove(witness, lockTxDigest(tx, book));
  return { tx, witness, change: changeNote, locks: slotNotes.slice(0, locks) };
}

// What a wallet keeps of the locks a mined lock transaction made, to act on them later: for each
// lock { keys, lock, index }, where `lock` is the state of its leaf (value, the owner address's
// diversifier d, rho, r, id, unlock, next) and `index` its place in the lock tree.
// built: what honestQLockTx returned. positions: the block result's lockPositions entry for it.
// terms: the block result's lockTerms. d: the diversifier of the owner address.
// slots: which slots to return; the real locks by default (an attack test may ask for an unused one).
export function honestLockStates({ built, positions, terms, keys, d, slots = built.locks.map((n) => n.slot) }) {
  if (typeof terms?.unlock !== 'bigint' || typeof terms?.next !== 'bigint') throw new Error('qr_build_lock_terms');
  const [nf0, nf1] = built.tx.nfs;
  return slots.map((j) => {
    const w = built.witness.slots[j];
    return { keys, index: positions[j], lock: { value: w.value, d, rho: lockOutputRho(nf0, nf1, j), r: w.r, id: built.tx.lockCms[j], ...terms } };
  });
}

const ZERO48 = Buffer.alloc(48);

// A private Reserve transaction (reserve_tx.js) for the lock `lock` ({ keys, lock, index } as
// honestLockStates gives it). mode 'withdraw': the lock comes back as one note to `addr`, less
// the fee. mode 'claim': the locked return of the next period the lock may claim comes as one
// note to `addr`, less the fee, and the lock goes back as a new leaf. mode 'vote': the lock
// casts `choice` (up, hold or down) on the ballot the next block's vote counts for (that epoch's
// inside its window, the next epoch's inside its cutoff) and goes back held until that ballot
// has closed (its unlock epoch is the epoch the vote names; C-1223 P2); a vote mints
// nothing, so `input` must pay its fee. input: a note of the wallet to carry in ({ keys, note, index }); a dummy derived from
// the wallet's key and the lock's nullifier fills the slot otherwise, so a rebuilt transaction
// shows the same nullifiers.
// unit, mint, num, noteValue and noteAsset are for attack tests only: an honest transaction
// names the lock's own unit, the epoch of the next block (a vote: the epoch its ballot's result
// takes effect in; a claim: the last period that has ended in the epoch of the period its leaf
// names; lastEnded gives it for a bare tree),
// and a note of exactly what goes in plus what the chain mints, less the fee.
// Returns the transaction, the witness, the note, what the chain mints, and `next`: the lock as
// it stands after the action, { keys, lock }, to act on again once its new leaf is mined (the
// block result's lockPositions gives its index); null after a withdrawal.
export function honestQReserve({
  ledger, tree = ledger?.tree, lockTree = ledger?.lockTree, book = bookOf(ledger), anchorSize, lockAnchorSize,
  mode, lock: held, input, choice, addr, to, fee, num, unit, mint, noteValue, noteAsset = SHE_ASSET, ct, prove, lastEnded,
  // A vote under the lock's second tag: a lock of 5.17 SHE has two on a ballot (reserve_tx.js).
  second = false,
  // leafR: the blinding of the commitment the lock goes back under, from that commitment's rho
  // (a wallet's own rule, lock.js lockBlind); outR: the note's. Random when not given.
  leafR, outR,
}) {
  needProver(prove);
  const newest = ledger ? ledger.newestAnchor() ?? { size: 0, lockSize: 0 } : null;
  if (anchorSize === undefined) anchorSize = newest ? newest.size : tree.size;
  if (lockAnchorSize === undefined) lockAnchorSize = newest ? newest.lockSize : lockTree.size;
  // A lock can act once the anchor holds its leaf: 9 to 16 blocks after it is mined.
  if (held.index >= lockAnchorSize) throw new Error('qr_build_unanchored');
  const { keys, lock: k, index } = held;
  const lockNf = lockNullifier(keys.nk, k.rho);
  let noteIn;
  if (input) {
    if (input.index >= anchorSize) throw new Error('qr_build_unanchored');
    const n = input.note;
    noteIn = { sk: input.keys.sk, d: n.d, value: n.value, asset: n.asset, rho: n.rho, r: n.r, index: input.index, siblings: tree.pathAt(input.index, anchorSize) };
  } else {
    noteIn = dummyInput(keys.sk, lockNf);
  }
  const noteNf = nullifier(nullifierKey(noteIn.sk), noteIn.rho);
  // A vote does not show its unit.
  if (unit === undefined) unit = mode === 'vote' ? UNIT_HIDDEN : RESERVE_LOCK_UNITS.indexOf(k.value);
  let newLeaf = ZERO48;
  let tag = ZERO48;
  let choiceByte = 0;
  let leaf;
  let next = null;
  // The same lock under a fresh commitment, naming `period` as the next it may claim and
  // `unlock` as the first epoch it may leave in (a vote: the epoch its ballot takes effect in).
  const putBack = (period, unlock = k.unlock) => {
    const rho = reserveRho(lockNf, noteNf, 0);
    leaf = { r: leafR ? leafR(rho) : randomBytes(32) };
    const state = { value: k.value, d: k.d, rho, r: leaf.r, id: k.id, unlock, next: period };
    newLeaf = lockLeaf(lockCommit({ value: state.value, addr: ownerTag(keys.nk, k.d), rho: state.rho, r: state.r }), state.id, state.unlock, state.next);
    next = { keys, lock: state };
  };
  if (mode === 'withdraw') {
    if (num === undefined) num = BigInt(ledger.nextEpoch());
    if (mint === undefined) mint = lockUnitRho(unit);
  } else if (mode === 'claim') {
    // The claim shows the last period that has ended in the epoch of the lock's own period,
    // not the lock's period (a period that has not ended is refused by the chain as early).
    if (num === undefined) {
      const ended = lastEnded ?? ledger?.lastEndedPeriod(Number(k.next / BigInt(RESERVE_PERIODS))) ?? null;
      num = ended !== null && ended >= k.next ? ended : k.next;
    }
    if (mint === undefined) mint = periodReturnRho(lockUnitRho(unit), ledger.rateOf(Number(num / BigInt(RESERVE_PERIODS))));
    putBack(k.next + 1n);
  } else if (mode === 'vote') {
    // A vote names the epoch its ballot's result takes effect in: the epoch it counts for (its
    // own inside the window, the next inside the cutoff: QLedger.voteEpoch) + 1. While an epoch
    // waits the chain takes no vote; the kit names the waiting epoch + 1 and is refused for that.
    if (num === undefined) num = BigInt(ledger.voteEpoch() ?? ledger.nextEpoch()) + 1n;
    if (mint === undefined) mint = 0n;
    choiceByte = QRESERVE_CHOICES.indexOf(choice);
    if (choiceByte < 1) throw new Error('qr_build_reserve_choice');
    tag = ballotTag(keys.sk, k.id, num, second);
    putBack(k.next, num);
  } else {
    throw new Error('qr_build_reserve_mode');
  }
  const out = { addr, value: noteValue ?? noteIn.value + mint - fee, asset: noteAsset, r: outR ?? randomBytes(32) };
  if (out.value < 0n) throw new Error('qr_build_reserve_funds');
  const note = { ...out, rho: reserveRho(lockNf, noteNf, 1) };
  const tx = {
    kind: QRESERVE_KIND,
    mode,
    lockAnchor: lockTree.rootAt(lockAnchorSize),
    noteAnchor: tree.rootAt(anchorSize),
    lockNf,
    noteNf,
    newLeaf,
    cm: noteCommit(note),
    tag,
    fee,
    num,
    unit,
    choice: choiceByte,
    // The note's delivery ciphertext (sealed to its receiver when named); opaque to the coin rules.
    ct: ct ?? deliveryOf(to, out),
  };
  const witness = { lock: { sk: keys.sk, ...k, index, siblings: lockTree.pathAt(index, lockAnchorSize) }, note: noteIn, out, ...(leaf ? { leaf } : {}) };
  tx.proof = prove(witness, reserveTxDigest(tx, book));
  return { tx, witness, note, mint, next };
}

const RESERVE_WITNESS_FIELDS = {
  lock: ['sk', 'd', 'value', 'rho', 'r', 'id', 'unlock', 'next', 'index', 'siblings'],
  note: WITNESS_FIELDS_INPUT,
  out: ['value', 'asset', 'addr', 'r'],
  leaf: ['r'],
};

// The attack mark for a Reserve transaction's witness: side is lock, note, out or (for an
// action that puts the lock back) leaf.
export function attackReserveWitness(witness, side, field, breakIt) {
  if (!Object.hasOwn(RESERVE_WITNESS_FIELDS, side) || !witness[side]) throw new Error('qr_attack_side');
  if (!RESERVE_WITNESS_FIELDS[side].includes(field)) throw new Error(`qr_attack_field:${field}`);
  const copy = { ...witness, lock: { ...witness.lock }, note: { ...witness.note }, out: { ...witness.out } };
  if (witness.leaf) copy.leaf = { ...witness.leaf };
  copy[side][field] = breakIt(copy[side][field]);
  return copy;
}

const RESERVE_LEAF_FIELDS = ['value', 'addr', 'id', 'unlock', 'next'];

// The attack mark for the leaf a Reserve action puts back: the honest new leaf with one of its
// fields broken, made again under the transaction's own rho and the witness's blinding. The
// proof is left as it was.
export function attackReserveLeaf(tx, witness, field, breakIt) {
  if (!RESERVE_LEAF_FIELDS.includes(field)) throw new Error(`qr_attack_field:${field}`);
  const k = witness.lock;
  const f = { value: k.value, addr: ownerTag(nullifierKey(k.sk), k.d), id: k.id, unlock: tx.mode === 'vote' ? tx.num : k.unlock, next: tx.mode === 'claim' ? k.next + 1n : k.next };
  f[field] = breakIt(f[field]);
  const cm = lockCommit({ value: f.value, addr: f.addr, rho: reserveRho(tx.lockNf, tx.noteNf, 0), r: witness.leaf.r });
  return attackQTx(tx, 'newLeaf', () => lockLeaf(cm, f.id, f.unlock, f.next));
}

// A batch: 2 to 8 spends of one wallet under one proof. `spends` is a list of
// { inputs, outputs, fee, cts } as honestQTx takes them. No note may be used twice.
// Returns the batch, each spend's witness, and each spend's two output notes.
export function honestQBatch({ ledger, tree = ledger.tree, book = bookOf(ledger), anchorSize, spends, prove }) {
  needProver(prove);
  if (!Array.isArray(spends) || spends.length < QBATCH_MIN || spends.length > QBATCH_MAX) throw new Error('qr_build_batch');
  const used = spends.flatMap((s) => s.inputs.map((x) => x.index));
  if (new Set(used).size !== used.length) throw new Error('qr_build_batch_repeat');
  const built = spends.map((s) => honestQTx({ ledger, tree, book, anchorSize, ...s, prove: () => undefined }));
  const txs = built.map(({ tx }) => { const { proof: _, ...core } = tx; return core; });
  const witnesses = built.map((b) => b.witness);
  const batch = { kind: QBATCH_KIND, txs, proof: prove(witnesses, batchDigest(txs, book)) };
  return { batch, witnesses, notes: built.map((b) => b.notes) };
}

// A replacement of a waiting batch (Owner ruling C-1005, SY-28 A item 9), built as the wallet
// builds it: every spend with the same inputs, so the batch shows the same spend tags, dummies
// included; each spend's outputs to the same addresses for the same amounts, except that its
// levy rises by its raise and its change output (index `change`) falls by as much, so each spend
// balances by itself; every output built again with fresh randomness, and a new proof.
// `spends` are the waiting copy's, as honestQBatch took them; `raises`: each spend's raise,
// REPLACE_MIN_RAISE_RHO each unless the wallet offers more (the batch's levy may be split any way,
// C-957: one spend may carry the raise of another). `replaced`: how many times this batch was
// replaced already. The wallet refuses, before anything is sent, raises under the minimum of
// REPLACE_MIN_RAISE_RHO once for each spend in all, a fourth replacement, a raise a spend's
// change cannot pay (or a raise on a spend of no change), and a spend's levy past the cap.
// Returns what honestQBatch returns, with the new spends and count.
export function honestQBatchReplace({ spends, raises, change = 1, replaced = 0, ...rest }) {
  if (!Number.isInteger(replaced) || replaced < 0) throw new Error('qr_build_replace_count');
  if (replaced >= REPLACE_MAX) throw new Error('qr_build_replace_limit');
  if (!Array.isArray(spends) || spends.length < QBATCH_MIN || spends.length > QBATCH_MAX) throw new Error('qr_build_batch');
  const each = raises ?? spends.map(() => REPLACE_MIN_RAISE_RHO);
  if (!Array.isArray(each) || each.length !== spends.length || each.some((r) => typeof r !== 'bigint' || r < 0n)) throw new Error('qr_build_replace_raise');
  if (each.reduce((sum, r) => sum + r, 0n) < REPLACE_MIN_RAISE_RHO * BigInt(spends.length)) throw new Error('qr_build_replace_raise');
  const next = spends.map((s, i) => {
    const raise = each[i];
    if (!Array.isArray(s.outputs) || s.outputs.length !== QTX_OUTPUTS || !s.outputs[change]) throw new Error('qr_build_outputs');
    if (raise > 0n && (s.outputs[change].value === 0n || s.outputs[change].value < raise)) throw new Error('qr_build_replace_change');
    if (s.fee + raise > LEVY_CAP_RHO) throw new Error('qr_build_replace_cap');
    return { ...s, outputs: s.outputs.map((o, k) => (k === change ? { ...o, value: o.value - raise } : { ...o })), fee: s.fee + raise };
  });
  const built = honestQBatch({ ...rest, spends: next });
  return { ...built, spends: next, replaced: replaced + 1 };
}

// The attack mark for one spend inside a batch: break one named field of spend i.
export function attackQBatch(batch, i, field, breakIt) {
  return attackQTx(batch, 'txs', (txs) => txs.map((tx, k) => (k === i ? attackQTx(tx, field, breakIt) : tx)));
}

// The one mark of an attack test: copy an honest transaction and break exactly one named field.
export function attackQTx(tx, field, breakIt) {
  if (!Object.hasOwn(tx, field)) throw new Error(`qr_attack_field:${field}`);
  const copy = { ...tx };
  for (const list of ['nfs', 'cms', 'lockCms', 'cts', 'txs']) if (Array.isArray(tx[list])) copy[list] = [...tx[list]];
  copy[field] = breakIt(copy[field]);
  Object.defineProperty(copy, 'attack', { value: field, enumerable: false });
  return copy;
}

const WITNESS_FIELDS = { inputs: WITNESS_FIELDS_INPUT, outputs: ['addr', 'value', 'asset', 'r', 'rho'] };

// The same mark for the secret half: copy an honest witness and break one input or output field.
export function attackWitness(witness, side, i, field, breakIt) {
  if (side !== 'inputs' && side !== 'outputs') throw new Error('qr_attack_side');
  const copy = { inputs: witness.inputs.map((w) => ({ ...w })), outputs: witness.outputs.map((w) => ({ ...w })) };
  if (!WITNESS_FIELDS[side].includes(field)) throw new Error(`qr_attack_field:${field}`);
  copy[side][i][field] = breakIt(copy[side][i][field]);
  return copy;
}

const LOCK_WITNESS_FIELDS = { inputs: WITNESS_FIELDS.inputs, slots: ['value', 'addr', 'r'], change: ['value', 'asset', 'addr', 'r'] };

// The same mark for a lock transaction's witness: side is inputs, slots or change (i is 0 for change).
export function attackLockWitness(witness, side, i, field, breakIt) {
  if (!Object.hasOwn(LOCK_WITNESS_FIELDS, side)) throw new Error('qr_attack_side');
  if (!LOCK_WITNESS_FIELDS[side].includes(field)) throw new Error(`qr_attack_field:${field}`);
  const copy = { inputs: witness.inputs.map((w) => ({ ...w })), slots: witness.slots.map((w) => ({ ...w })), change: { ...witness.change } };
  const row = side === 'change' ? copy.change : copy[side][i];
  row[field] = breakIt(row[field]);
  return copy;
}

// An attack on the lock slots that a prover in control of the whole transaction would make: change
// the slot values, then rebuild every lock commitment and the proof for them. Everything else
// (inputs, change, fee, public lock count) stays as the honest transaction had it.
export function attackLockSlots(tx, witness, breakValues, { book = QR_REGTEST_BOOK, prove } = {}) {
  needProver(prove);
  const values = breakValues(witness.slots.map((w) => w.value));
  const bad = attackLockWitness(witness, 'slots', 0, 'value', (v) => v);
  bad.slots.forEach((w, j) => { w.value = values[j]; });
  const rebuilt = attackQTx(tx, 'lockCms', () => bad.slots.map((w, j) => lockCommit({ ...w, rho: lockOutputRho(tx.nfs[0], tx.nfs[1], j) })));
  return { tx: attackQTx(rebuilt, 'proof', () => prove(bad, lockTxDigest(rebuilt, book))), witness: bad };
}

const CLAIM_WITNESS_FIELDS = { slots: ['cks', 's', 'amount', 'index', 'siblings', 'dummy'], output: ['value', 'asset', 'addr', 'r'] };

// The same mark for a claim's witness: side is slots or output (i is 0 for output).
export function attackClaimWitness(witness, side, i, field, breakIt) {
  if (!Object.hasOwn(CLAIM_WITNESS_FIELDS, side)) throw new Error('qr_attack_side');
  if (!CLAIM_WITNESS_FIELDS[side].includes(field)) throw new Error(`qr_attack_field:${field}`);
  const copy = { slots: witness.slots.map((w) => ({ ...w })), output: { ...witness.output } };
  const row = side === 'output' ? copy.output : copy.slots[i];
  row[field] = breakIt(row[field]);
  return copy;
}

export { publicInputs, lockPublicInputs, batchPublicInputs, claimPublicInputs, reservePublicInputs };
