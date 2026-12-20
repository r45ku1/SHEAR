// A wallet's scan of a block from its scan-only body (R158): the cores and the delivery
// ciphertexts of the block's transactions, with the proofs dropped and their root kept, as
// QNode.serveScan serves it with the block's coinbase and template. The wallet holds the chain's
// headers (checked for links and work) and its own copy of the note tree; it reads a block only
// once the body is the one its header names, and counts a note only once the note it opened is
// the one whose commitment the block put in the tree. It keeps its own copy of the claim tree
// too: the node serves each block's DINS credits with the body, and the wallet takes them only
// once they make the claim root the block names (a credit is the wallet's when it holds the
// share's secret; see dins.js).
//
// What binds a scan-only body to the block: the header's body root covers the template and the
// coinbase digest; the template's core, delivery and proof roots cover the items in order (the
// proof root stands for the dropped proofs); the template's note root is the note tree after
// the block, so every money note's commitment has the place the wallet gives it; and its claim
// root is the claim tree after the block, so every credit has its place and its amount.
import { decodeHeader, bodyRootFrom, tierRoots, prunedTxs } from './block.js';
import { coinbaseDigest, decodeCoinbase, encodeCoinbase } from './share_dag.js';
import { noteCommit } from './note.js';
import { QLOCK_KIND } from './lock.js';
import { QBATCH_KIND } from './batch.js';
import { QCLAIM_KIND, claimLeaf } from './dins.js';
import { QRESERVE_KIND } from './reserve_tx.js';

const same = (a, b) => Buffer.isBuffer(a) && Buffer.isBuffer(b) && a.equals(b);

// The money notes one transaction puts in the note tree, in their order there, each with the
// ciphertext that delivers it: two for a spend, one for a claim or a Reserve transaction, the
// change (its first ciphertext) for a lock transaction, one pair per spend of a batch.
function notesOf(tx) {
  if (tx.kind === QCLAIM_KIND || tx.kind === QRESERVE_KIND) return [{ cm: tx.cm, ct: tx.ct }];
  if (tx.kind === QLOCK_KIND) return [{ cm: tx.changeCm, ct: tx.cts[0] }];
  if (tx.kind === QBATCH_KIND) return tx.txs.flatMap((s) => s.cms.map((cm, i) => ({ cm, ct: s.cts[i] })));
  return tx.cms.map((cm, i) => ({ cm, ct: tx.cts[i] }));
}

const isCredit = (c) => c !== null && typeof c === 'object' && Object.keys(c).sort().join(',') === 'amount,commitment';

// Read one block from its scan-only body. header: the block's 128-byte header, from the
// wallet's checked chain. served: { coinbase, template, body, credits } as serveScan gives them.
// tree, claimTree: the wallet's note tree and claim tree up to the block before; the block's
// notes and credits are appended to them only when all of the block holds. Returns
// { ok: true, notes: [{ at, cm, ct, position }], credits: [{ commitment, amount, position }],
// claimNullifiers } (at: the item of the block; claimNullifiers: those the block's claims show,
// 8 a claim) or { ok: false, reason }, the trees unchanged:
//   scan_shape    not a scan-only body: proofs present, ciphertexts dropped, or parts missing
//   scan_header   the template and coinbase are not the ones the header names
//   scan_body     the items are not the ones the template names
//   scan_note_root  the block's notes do not make the note root the block names after it: the
//                 wallet's tree is not the chain's before this block (a block left out)
//   scan_claim_root the credits served do not make the claim root the block names after it:
//                 not the block's own credits, or the wallet's claim tree is not the chain's
export function scanBlock(header, served, tree, claimTree) {
  let txs;
  let notes;
  let leaves;
  const { credits } = served ?? {};
  try {
    const { coinbase, template, body } = served ?? {};
    if (!Array.isArray(credits) || !credits.every(isCredit)) return { ok: false, reason: 'scan_shape' };
    if (body === null || typeof body !== 'object' || !Array.isArray(body.items) || !Buffer.isBuffer(body.proofRoot) || body.deliveryRoot !== undefined) return { ok: false, reason: 'scan_shape' };
    if (template === null || typeof template !== 'object' || Object.hasOwn(template, 'coinbase')) return { ok: false, reason: 'scan_shape' };
    const digest = coinbaseDigest(decodeCoinbase(encodeCoinbase(coinbase)));
    if (!bodyRootFrom({ ...template, coinbase: digest }).equals(decodeHeader(header).bodyRoot)) return { ok: false, reason: 'scan_header' };
    const roots = tierRoots(body);
    if (!same(roots.core, template.coreRoot) || !same(roots.delivery, template.deliveryRoot) || !same(roots.proof, template.proofRoot) || BigInt(body.items.length) !== template.items) {
      return { ok: false, reason: 'scan_body' };
    }
    txs = prunedTxs(body);
    notes = txs.flatMap((tx, at) => notesOf(tx).map((n) => ({ at, ...n })));
    if (!tree.rootWith(notes.map((n) => n.cm)).equals(template.noteRoot)) return { ok: false, reason: 'scan_note_root' };
    leaves = credits.map((c) => claimLeaf(c.commitment, c.amount));
    if (!claimTree.rootWith(leaves).equals(template.claimRoot)) return { ok: false, reason: 'scan_claim_root' };
  } catch (e) {
    return { ok: false, reason: `scan_shape:${e.message}` };
  }
  return {
    ok: true,
    notes: notes.map((n) => ({ ...n, position: tree.append(n.cm) })),
    credits: credits.map((c, i) => ({ commitment: c.commitment, amount: c.amount, position: claimTree.append(leaves[i]) })),
    claimNullifiers: txs.filter((tx) => tx.kind === QCLAIM_KIND).flatMap((tx) => tx.nfs),
  };
}

// Does a note the wallet opened from a ciphertext count? Only when it is the note whose
// commitment the block put at that place: { value, asset, addr, rho, r } as the wallet holds it
// (addr: the wallet's own owner tag for the diversifier the ciphertext names; rho: from the
// transaction's nullifiers and the output's index). A ciphertext that says another value, asset,
// owner or blinding gives a note that is not counted.
export function noteCounts(found, note) {
  try {
    return same(noteCommit(note), found?.cm);
  } catch {
    return false;
  }
}
