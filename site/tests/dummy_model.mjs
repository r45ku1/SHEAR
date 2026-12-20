/**
 * Reference model of the whitepaper's dummy inputs (section 4: input classes of two and eight, unused slots filled
 * with dummy inputs inside the proof; section 5: a claim's unused slots padded exactly as a spend's), for the site
 * tests only. It is not node or circuit code: the dummy-select gadget is not built yet (roadmap row R155) and comes
 * with the ADMIT_SPEND v3 pin. The model states the owner's rules (21 Nov 2026) in the smallest exact form, after the
 * constraint design in the MEASURED-figures pack (section 1.3):
 *
 * - One hidden bit d per input slot, boolean: d (1 - d) = 0. The same d drives all three selections.
 * - Ownership point: O_eff = O when d = 0 (a real slot uses the leaf's O); a dummy slot uses a free O*.
 * - Tag base: I_eff = I + d (J - I). J is a fixed public point from its own generator label (the dummy generator),
 *   with no known discrete-log relation to any other generator, so a dummy's tag is L = x J and a real tag is
 *   L = x Hp(admitPub).
 * - Value commitment: C_eff = C + d (Z - C), with Z a commitment to value zero (blind 1), so a dummy's value is zero.
 * - Path check unchanged: every slot, dummy or real, proves a real path from the leaf's (O, I, C) to the public root.
 * - SA+L outside the circuit binds the tag: O_eff = x B and L = x I_eff.
 * - Balance: C~ = C_eff - c H for every slot, and sum C_out + fee G = sum C~ + excess H.
 * - The verifier also checks the record count equals the class (2 or 8), every tag is not the identity, and tags are
 *   distinct within the transaction and absent from the spent set, so dummy tags enter the spent set too.
 * - The wallet derives the class draw and every dummy's secret from its key and the spend's real inputs (planSlots),
 *   so a rebuilt or replacement copy of a spend shows the same class and the same tags.
 *
 * Points are modelled as linear combinations of independent generators (label -> scalar mod the group order), so two
 * points are equal only when every coefficient is: exactly the "no known discrete-log relation" the design assumes.
 * G carries value and H blinding. Scalars are BigInt; nothing rounds.
 */
import { createHash, randomBytes } from 'node:crypto';

/** The Ed25519 prime-order subgroup order. */
export const ORDER = 2n ** 252n + 27742317777372353535851937790883648493n;
/** A spend (and a claim) uses one of two input classes. */
export const CLASSES = [2, 8];

const mod = (k) => ((k % ORDER) + ORDER) % ORDER;

/** A point: a frozen map from generator label to a non-zero scalar. The identity is the empty map. */
function pt(terms) {
  const out = {};
  for (const [label, k] of Object.entries(terms)) {
    const v = mod(k);
    if (v !== 0n) out[label] = v;
  }
  return Object.freeze(out);
}
export const gen = (label) => pt({ [label]: 1n });
export function add(...ps) {
  const acc = {};
  for (const p of ps) for (const [l, k] of Object.entries(p)) acc[l] = (acc[l] || 0n) + k;
  return pt(acc);
}
export const mul = (k, p) => pt(Object.fromEntries(Object.entries(p).map(([l, v]) => [l, v * BigInt(k)])));
export const sub = (a, b) => add(a, mul(-1n, b));
export function eq(a, b) {
  const ka = Object.keys(a).sort();
  const kb = Object.keys(b).sort();
  return ka.length === kb.length && ka.every((l, i) => l === kb[i] && a[l] === b[l]);
}
export const isIdentity = (p) => Object.keys(p).length === 0;

/** The public generators: B and H as in the spend; G (value); J, the separate dummy generator; Z = 0 G + 1 H. */
export const B = gen('B');
export const G = gen('G');
export const H = gen('H');
export const J = gen('J');
export const Z = H;

/** A fresh random scalar. */
export const scalar = () => mod(BigInt('0x' + randomBytes(32).toString('hex'))) || 1n;
/** A value commitment: v G + r H. */
export const commit = (v, r) => add(mul(v, G), mul(r, H));
/** A note's key-image base Hp(admitPub): a point of its own, unrelated to J. */
const hp = (id) => gen(`Hp:${id}`);

/** A note tree: each leaf is (O, I, C); the root commits to every leaf. */
export function newTree(notes) {
  const leaves = new Map();
  for (const n of notes) leaves.set(n.id, Object.freeze({ O: mul(n.x, B), I: hp(n.id), C: commit(n.value, n.blind) }));
  const h = createHash('sha256');
  for (const [id, l] of leaves) h.update(JSON.stringify([id, l], (_, v) => (typeof v === 'bigint' ? v.toString() : v)));
  return { root: h.digest('hex'), leaves };
}
/** The membership path of a leaf: valid only against its tree's root. */
export const pathOf = (tree, id) => ({ root: tree.root, id });

function pathOk(slot, tree) {
  const p = slot.path;
  if (!p || p.root !== tree.root || !tree.leaves.has(p.id)) return false;
  const leaf = tree.leaves.get(p.id);
  return eq(leaf.O, slot.leaf.O) && eq(leaf.I, slot.leaf.I) && eq(leaf.C, slot.leaf.C);
}

/** A real input: d = 0, the leaf's own points, tag x Hp(admitPub). */
export function realSlot(tree, note, c = scalar()) {
  const leaf = tree.leaves.get(note.id);
  return { d: 0n, leaf, path: pathOf(tree, note.id), x: note.x, O_eff: leaf.O, I_eff: leaf.I, C_eff: leaf.C, L: mul(note.x, leaf.I), c, Ct: sub(leaf.C, mul(c, H)) };
}

/** A correct dummy input: d = 1 over any real leaf (with its path), a free O* = x B, tag x J, value zero. */
export function dummySlot(tree, leafId, x = scalar(), c = scalar()) {
  const leaf = tree.leaves.get(leafId);
  return { d: 1n, leaf, path: pathOf(tree, leafId), x, O_eff: mul(x, B), I_eff: J, C_eff: Z, L: mul(x, J), c, Ct: sub(Z, mul(c, H)) };
}

/** A scalar derived from labelled parts (never zero). */
const derive = (...parts) => {
  const x = createHash('sha256');
  for (const p of parts) x.update(String(p)).update('\x00');
  return mod(BigInt('0x' + x.digest('hex'))) || 1n;
};
/** A tag as a stable string, for ordering and for the spent set. */
const tagKey = (L) => JSON.stringify(Object.entries(L).sort().map(([l, k]) => [l, k.toString()]));

/** The class upgrade every wallet uses: the larger class with probability one in ten. */
export const UPGRADE = { num: 1n, den: 10n };

/**
 * A spend's slots, derived (whitepaper section 4; PA P2-1): the class draw and every dummy's secret come from the
 * wallet's key and the spend's real inputs (their tags), never from a fresh draw, so every rebuilt or replacement copy
 * of the spend (after eviction, a reorg of its anchor or a fee bump) shows the same class and exactly the same tags.
 * The smallest class that fits is taken, or the larger one when the derived draw falls under UPGRADE. Each dummy sits
 * over a real leaf chosen by the same derivation and proves its path; only the value blinding c is fresh.
 */
export function planSlots(tree, walletKey, realNotes) {
  if (!walletKey) throw new Error('dummy model: a spend plan needs the wallet key');
  const real = realNotes.map((n) => realSlot(tree, n));
  const seed = real.map((s) => tagKey(s.L)).sort().join('|');
  const fits = CLASSES.find((c) => c >= real.length);
  if (fits === undefined) throw new Error('dummy model: more real inputs than the largest class');
  const draw = derive('dummy-class', walletKey, seed) % UPGRADE.den;
  const cls = fits < CLASSES.at(-1) && draw < UPGRADE.num ? CLASSES.at(-1) : fits;
  const ids = [...tree.leaves.keys()];
  const slots = [...real];
  for (let i = real.length; i < cls; i++) {
    const x = derive('dummy-secret', walletKey, seed, i);
    const leafId = ids[Number(derive('dummy-leaf', walletKey, seed, i) % BigInt(ids.length))];
    slots.push(dummySlot(tree, leafId, x));
  }
  return slots;
}

/** Recompute a slot's C~ after a test changes its C_eff (the prover controls c and C~). */
export const reblind = (slot) => ({ ...slot, Ct: sub(slot.C_eff, mul(slot.c, H)) });

/**
 * A spend over the given slots and outputs, balanced: the excess is computed so that
 * sum C_out + fee G = sum C~ + excess H holds whenever the values balance.
 */
export function buildSpend(slots, outputs, fee = 0n) {
  const outs = outputs.map(({ v, r }) => commit(v, r));
  const lhs = add(...outs, mul(fee, G));
  const rhs = add(...slots.map((s) => s.Ct));
  const excess = (sub(lhs, rhs).H || 0n);
  return { cls: slots.length, slots, outs, fee, excess };
}

/** Every per-slot rule; throws on the first broken one. */
export function verifySlot(slot, tree) {
  const { d } = slot;
  if (d !== 0n && d !== 1n) throw new Error('dummy model: d is not boolean');
  if (!pathOk(slot, tree)) throw new Error('dummy model: the slot proves no path to the root');
  if (d === 0n && !eq(slot.O_eff, slot.leaf.O)) throw new Error('dummy model: a real slot uses the leaf\'s own O');
  if (!eq(slot.I_eff, add(slot.leaf.I, mul(d, sub(J, slot.leaf.I))))) throw new Error('dummy model: I_eff is not the selection by d');
  if (!eq(slot.C_eff, add(slot.leaf.C, mul(d, sub(Z, slot.leaf.C))))) throw new Error('dummy model: C_eff is not the selection by d (a dummy\'s value is zero)');
  if (!eq(slot.O_eff, mul(slot.x, B))) throw new Error('dummy model: SA+L: O_eff is not x B');
  if (!eq(slot.L, mul(slot.x, slot.I_eff))) throw new Error('dummy model: SA+L: the tag is not x I_eff');
  if (isIdentity(slot.L)) throw new Error('dummy model: the tag is the identity');
  if (!eq(slot.Ct, sub(slot.C_eff, mul(slot.c, H)))) throw new Error('dummy model: C~ is not C_eff - c H');
}

/** A spend's rules: the class, every slot, distinct unspent tags, balance. Throws on the first broken one. */
export function verifySpend(tx, { tree, spent = new Set() }) {
  if (!CLASSES.includes(tx.cls) || tx.slots.length !== tx.cls) throw new Error('dummy model: the record count is not the class (2 or 8)');
  for (const s of tx.slots) verifySlot(s, tree);
  const seen = new Set();
  for (const s of tx.slots) {
    const k = tagKey(s.L);
    if (seen.has(k)) throw new Error('dummy model: a tag repeats within the transaction');
    if (spent.has(k)) throw new Error('dummy model: a tag is already in the spent set');
    seen.add(k);
  }
  if (!eq(add(...tx.outs, mul(tx.fee, G)), add(...tx.slots.map((s) => s.Ct), mul(tx.excess, H)))) throw new Error('dummy model: the spend does not balance');
  return true;
}

/** Accept a verified spend: every tag, dummy or real, enters the spent set. */
export function applySpend(tx, ctx) {
  verifySpend(tx, ctx);
  for (const s of tx.slots) ctx.spent.add(tagKey(s.L));
}
