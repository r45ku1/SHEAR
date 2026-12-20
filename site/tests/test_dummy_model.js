// The owner's dummy-input rules (21 Nov 2026), checked on the reference model in dummy_model.mjs: a dummy input
// fills an unused slot of a spend's (or a claim's) input class inside the proof; its value is forced to zero, it
// always proves a real path from a leaf to the root, and its tag is computed from the separate dummy generator,
// L = x J, never a free random value, so it cannot be made to equal a real spend tag. The model mirrors the
// constraint design in the MEASURED-figures pack (section 1.3): one boolean d per slot driving the O_eff, I_eff and
// C_eff selections, C_eff = Z for value zero, and the path check always on the leaf.
//
// This is a reference model, not the circuit. The real circuit test (the dummy-select gadget in the ADMITv3 spend
// circuit, red cases for each rule below) comes with the ADMIT_SPEND v3 pin (roadmap row R155); this model is the
// rule that circuit has to meet.
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import * as dm from './dummy_model.mjs';

const { newTree, realSlot, dummySlot, reblind, buildSpend, verifySpend, applySpend, commit, gen, mul, add, scalar, B, H, J, Z } = dm;

/** Four real notes in the tree; Alice owns n1 and n2, Bob owns n3. */
function world() {
  const alice = scalar();
  const bob = scalar();
  const notes = [
    { id: 'n1', x: alice, value: 70n, blind: scalar() },
    { id: 'n2', x: alice, value: 30n, blind: scalar() },
    { id: 'n3', x: bob, value: 50n, blind: scalar() },
    { id: 'n4', x: scalar(), value: 9n, blind: scalar() },
  ];
  const tree = newTree(notes);
  return { tree, notes, ctx: { tree, spent: new Set() } };
}

/** A class-2 spend of one real note and one dummy slot (dummy over leaf `dummyLeaf`), paying `pay` plus change. */
function oneRealOneDummy(w, { real = w.notes[0], dummy, pay = 60n, fee = 1n } = {}) {
  const slots = [realSlot(w.tree, real), dummy || dummySlot(w.tree, 'n4')];
  const total = real.value - fee;
  return buildSpend(slots, [{ v: pay, r: scalar() }, { v: total - pay, r: scalar() }], fee);
}

describe('dummy inputs: reference model of the owner\'s rules', () => {
  it('accepts a correct dummy: d = 1 over a real leaf with its path, tag x J from the dummy generator, value zero', () => {
    const w = world();
    const tx = oneRealOneDummy(w);
    assert.equal(verifySpend(tx, w.ctx), true);
    assert.deepEqual(tx.slots[1].C_eff, Z, 'the dummy\'s effective commitment is Z, value zero');
    // A class-8 spend: one real input and seven dummies, every dummy over a real leaf with a fresh x.
    const slots = [realSlot(w.tree, w.notes[2]), ...Array.from({ length: 7 }, (_, i) => dummySlot(w.tree, w.notes[i % 4].id))];
    assert.equal(verifySpend(buildSpend(slots, [{ v: 40n, r: scalar() }, { v: 9n, r: scalar() }], 1n), w.ctx), true);
  });

  it('a dummy\'s tag enters the spent set like a real one, so it can never be shown again', () => {
    const w = world();
    const d = dummySlot(w.tree, 'n4');
    applySpend(oneRealOneDummy(w, { dummy: d }), w.ctx);
    const again = buildSpend([realSlot(w.tree, w.notes[2]), d], [{ v: 49n, r: scalar() }, { v: 0n, r: scalar() }], 1n);
    assert.throws(() => verifySpend(again, w.ctx), /already in the spent set/);
  });

  it('(a) rejects a dummy input with a non-zero value, even when the outputs balance with it', () => {
    const w = world();
    // The dummy claims C_eff = 5 G + r H instead of Z; the outputs take the 5 it would mint.
    const minted = reblind({ ...dummySlot(w.tree, 'n4'), C_eff: commit(5n, scalar()) });
    const tx = buildSpend([realSlot(w.tree, w.notes[0]), minted], [{ v: 60n, r: scalar() }, { v: 14n, r: scalar() }], 1n);
    assert.throws(() => verifySpend(tx, w.ctx), /C_eff is not the selection by d/);
    // The leaf's own value cannot be carried into a dummy slot either.
    const carried = reblind({ ...dummySlot(w.tree, 'n3'), C_eff: w.tree.leaves.get('n3').C });
    const tx2 = buildSpend([realSlot(w.tree, w.notes[0]), carried], [{ v: 100n, r: scalar() }, { v: 19n, r: scalar() }], 1n);
    assert.throws(() => verifySpend(tx2, w.ctx), /C_eff is not the selection by d/);
  });

  it('(b) rejects a dummy input with no path: none at all, a leaf outside the tree, or a path to another root', () => {
    const w = world();
    const none = { ...dummySlot(w.tree, 'n4'), path: null };
    assert.throws(() => verifySpend(oneRealOneDummy(w, { dummy: none }), w.ctx), /no path to the root/);
    const outside = { ...dummySlot(w.tree, 'n4'), leaf: { O: mul(scalar(), B), I: gen('Hp:nowhere'), C: Z } };
    assert.throws(() => verifySpend(oneRealOneDummy(w, { dummy: outside }), w.ctx), /no path to the root/);
    const other = newTree([{ id: 'n4', x: scalar(), value: 0n, blind: 1n }]);
    const elsewhere = { ...dummySlot(other, 'n4') };
    assert.throws(() => verifySpend(oneRealOneDummy(w, { dummy: elsewhere }), w.ctx), /no path to the root/);
  });

  it('(c) rejects a dummy whose tag is a free random value instead of x J', () => {
    const w = world();
    const free = { ...dummySlot(w.tree, 'n4'), L: gen(`random:${scalar()}`) };
    assert.throws(() => verifySpend(oneRealOneDummy(w, { dummy: free }), w.ctx), /the tag is not x I_eff/);
    // A multiple of J that SA+L does not bind (not this slot's x) is a free value too.
    const d = dummySlot(w.tree, 'n4');
    const unbound = { ...d, L: add(d.L, J) };
    assert.throws(() => verifySpend(oneRealOneDummy(w, { dummy: unbound }), w.ctx), /the tag is not x I_eff/);
  });

  it('(d) rejects a dummy tag equal to a real spend tag, waiting in the mempool or already spent', () => {
    const w = world();
    // Bob's real spend of n3 waits in the mempool; a copied tag in a dummy slot would block it.
    const bobs = buildSpend([realSlot(w.tree, w.notes[2]), dummySlot(w.tree, 'n4')], [{ v: 49n, r: scalar() }, { v: 0n, r: scalar() }], 1n);
    assert.equal(verifySpend(bobs, w.ctx), true);
    const copied = { ...dummySlot(w.tree, 'n4'), L: bobs.slots[0].L };
    assert.throws(() => verifySpend(oneRealOneDummy(w, { dummy: copied }), w.ctx), /the tag is not x I_eff/);
    // Once Bob's spend is in a block, the copy fails on the spent set as well as on the tag rule.
    applySpend(bobs, w.ctx);
    assert.throws(() => verifySpend(oneRealOneDummy(w, { dummy: copied }), w.ctx), /the tag is not x I_eff|already in the spent set/);
  });

  it('d is boolean, and one d drives all three selections: a slot mixing a dummy tag with a real value is refused', () => {
    const w = world();
    const d2 = reblind({ ...dummySlot(w.tree, 'n4'), d: 2n });
    assert.throws(() => verifySpend(oneRealOneDummy(w, { dummy: d2 }), w.ctx), /d is not boolean/);
    // A split selection: the tag from J (unlinkable to n3), but n3's own value carried, with a free O*. Under d = 1
    // the value selection fails; under d = 0 the ownership and tag selections fail.
    for (const d of [1n, 0n]) {
      const s = dummySlot(w.tree, 'n3');
      const mixed = reblind({ ...s, d, C_eff: w.tree.leaves.get('n3').C });
      const tx = buildSpend([realSlot(w.tree, w.notes[0]), mixed], [{ v: 100n, r: scalar() }, { v: 19n, r: scalar() }], 1n);
      assert.throws(() => verifySpend(tx, w.ctx), /selection by d|uses the leaf's own O/, `d = ${d}`);
    }
  });

  // CA P3-1 (lane round on 704cc861): every refusal check of the model is reached, so deleting any one of them fails a
  // test. These cases pass on the model as it stands; each fails on the mutant that drops its check.
  it("a real input's tag is bound to its own key, and the spend-level rules refuse a wrong class, a repeated tag, an identity tag, a tampered C~ and an unbalanced spend", () => {
    const w = world();
    const n1 = w.notes[0];
    // Key binding (SA+L): the same note under a second tag. The leaf's own O stays, the tag uses another secret.
    const other = n1.x + 1n;
    const rebound = { ...realSlot(w.tree, n1), x: other, L: mul(other, w.tree.leaves.get('n1').I) };
    const secondTag = buildSpend([rebound, dummySlot(w.tree, 'n4')], [{ v: 60n, r: scalar() }, { v: 9n, r: scalar() }], 1n);
    assert.throws(() => verifySpend(secondTag, w.ctx), /SA\+L: O_eff is not x B/, 'one note cannot be spent under a second tag');
    // The record count is the class: two or eight, never three or one.
    const three = buildSpend([realSlot(w.tree, n1), dummySlot(w.tree, 'n4'), dummySlot(w.tree, 'n3')], [{ v: 60n, r: scalar() }, { v: 9n, r: scalar() }], 1n);
    assert.throws(() => verifySpend(three, w.ctx), /the record count is not the class/, 'a three-slot spend');
    const one = buildSpend([realSlot(w.tree, n1)], [{ v: 60n, r: scalar() }, { v: 9n, r: scalar() }], 1n);
    assert.throws(() => verifySpend(one, w.ctx), /the record count is not the class/, 'a one-slot spend');
    // Two dummies with one secret show one tag twice.
    const x = scalar();
    const eight = [realSlot(w.tree, n1), dummySlot(w.tree, 'n2', x), dummySlot(w.tree, 'n3', x), ...Array.from({ length: 5 }, () => dummySlot(w.tree, 'n4'))];
    const twice = buildSpend(eight, [{ v: 60n, r: scalar() }, { v: 9n, r: scalar() }], 1n);
    assert.throws(() => verifySpend(twice, w.ctx), /a tag repeats within the transaction/, 'two dummies with one secret');
    // A dummy with a zero secret shows the identity as its tag.
    assert.throws(() => verifySpend(oneRealOneDummy(w, { dummy: dummySlot(w.tree, 'n4', 0n) }), w.ctx), /the tag is the identity/, 'a zero-secret dummy');
    // A tampered C~ (not C_eff - c H).
    const d = dummySlot(w.tree, 'n4');
    assert.throws(() => verifySpend(oneRealOneDummy(w, { dummy: { ...d, Ct: add(d.Ct, H) } }), w.ctx), /C~ is not C_eff - c H/, 'a tampered C~');
    // Outputs one rho over the inputs.
    const tx = oneRealOneDummy(w);
    const over = { ...tx, outs: [add(tx.outs[0], mul(1n, gen('G'))), tx.outs[1]] };
    assert.throws(() => verifySpend(over, w.ctx), /the spend does not balance/, 'one rho minted');
    assert.equal(verifySpend(tx, w.ctx), true, 'the untouched spend is valid');
  });

  // PA P2-1 (lane round on 704cc861): a rebuilt spend (after eviction, a reorg of its anchor or a fee bump) shows the
  // same class and exactly the same tags, so two copies never intersect on the real tag. The class draw and every
  // dummy's secret are derived from the wallet's key and the spend's real inputs; no fresh secret is drawn per build.
  it('a rebuilt spend shows the same class and exactly the same dummy tags; a fresh secret per build is gone', () => {
    assert.equal(typeof dm.planSlots, 'function', 'the model derives a spend\'s slots from the wallet key and its real inputs');
    const w = world();
    const key = 'wallet-key-A';
    const tagSet = (slots) => slots.map((s) => JSON.stringify(Object.entries(s.L).sort().map(([l, k]) => [l, String(k)]))).sort();
    for (const real of [[w.notes[0]], [w.notes[0], w.notes[1]], [w.notes[2]]]) {
      const first = dm.planSlots(w.tree, key, real);
      const rebuilt = dm.planSlots(w.tree, key, real);
      assert.ok([2, 8].includes(first.length), 'a class of two or eight');
      assert.equal(rebuilt.length, first.length, 'the rebuilt copy has the same class');
      assert.deepEqual(tagSet(rebuilt), tagSet(first), 'the rebuilt copy shows exactly the same tags');
      const pay = real.reduce((a, n) => a + n.value, 0n) - 1n;
      assert.equal(verifySpend(buildSpend(first, [{ v: pay, r: scalar() }, { v: 0n, r: scalar() }], 1n), w.ctx), true, 'the derived spend is valid');
      assert.equal(verifySpend(buildSpend(rebuilt, [{ v: pay, r: scalar() }, { v: 0n, r: scalar() }], 1n), w.ctx), true, 'the rebuilt spend is valid');
      // Another wallet key, or other real inputs, give other dummy tags.
      const otherKey = dm.planSlots(w.tree, 'wallet-key-B', real);
      const dummyTags = (slots) => tagSet(slots.filter((s) => s.d === 1n));
      if (first.length === otherKey.length && first.length > real.length) assert.notDeepEqual(dummyTags(otherKey), dummyTags(first), 'another wallet key gives other dummy tags');
    }
    // The class upgrade is drawn from the same derivation at the fixed rate every wallet uses (one in ten), never per
    // build: over many derived spends of one real note the upgrade rate is near one in ten, and each is repeatable.
    let upgraded = 0;
    for (let i = 0; i < 400; i++) {
      const k = `wallet-${i}`;
      const a = dm.planSlots(w.tree, k, [w.notes[0]]).length;
      assert.equal(dm.planSlots(w.tree, k, [w.notes[0]]).length, a, `${k}: the class is repeatable`);
      if (a === 8) upgraded += 1;
    }
    assert.ok(upgraded >= 20 && upgraded <= 60, `about one in ten upgraded: ${upgraded} of 400`);
    // The withdrawn behaviour, for the record: a dummy built with a fresh secret shows a new tag each build.
    assert.notDeepEqual(dummySlot(w.tree, 'n4').L, dummySlot(w.tree, 'n4').L, 'a fresh secret per build gives a new tag');
  });
});
