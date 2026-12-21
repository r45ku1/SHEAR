// The launch gate's referee of the wallet layer (tests/launch_gate/wallet_layer.js refereeWallet)
// on a chain and a wallet written out here: it passes a wallet that shows what the chain holds,
// at the heights the rules give, and names each way a wallet can be late, early or wrong.
import { test } from 'node:test';
import assert from 'node:assert/strict';

import { refereeWallet } from './launch_gate/wallet_layer.js';
import { firstSpendHeight, noteClass, LEVEL_MOST_MS, levelMostMs } from './launch_gate/rule.js';

const CM = (n) => n.toString(16).padStart(96, '0');
const ROOT = (h) => `root${h}`;

// A chain: one credit of the wallet in each of blocks 3..30 (claim-tree places 0..27, 10 units
// each), a hand claim of place 0 built at 3 and in block 5, an automatic claim of places 1..26
// built at 29 (the block whose credit filled the set) and in block 30, a send built at 40 and in
// block 42 spending the hand claim's note, and a last claim of place 27 built at 44, in block 46.
function chain() {
  const credits = [];
  for (let h = 3; h <= 30; h++) credits.push({ h, index: h - 3, amount: 10n, commitment: `c${h}`, s: Buffer.from([h]) });
  const landed = new Map([[CM(1), 5], [CM(2), 30], [CM(3), 42], [CM(4), 42], [CM(5), 46]]);
  const claimedAt = new Map();
  const follower = {
    log: Array.from({ length: 61 }, (_, h) => ({ h, claimRoot: ROOT(h) })),
    credits: () => credits,
    landedAt: (cm) => landed.get(cm) ?? null,
    collected: (_w, c) => claimedAt.has(c.index),
  };
  return { follower, credits, claimedAt };
}

// What a wallet that is right shows at each block 3..60.
function rightWallet({ claimedAt }) {
  const claims = [
    { t: 'claim', how: 'hand', firedAt: 3, builtAt: 3, due: null, ps: [0], cm: CM(1), value: '9', fee: '1', anchor: ROOT(3) },
    { t: 'claim', how: 'auto', firedAt: 29, builtAt: 29, due: 26, ps: Array.from({ length: 26 }, (_, i) => i + 1), cm: CM(2), value: '259', fee: '1', anchor: ROOT(29) },
    { t: 'claim', how: 'final', firedAt: 44, builtAt: 44, due: null, ps: [27], cm: CM(5), value: '9', fee: '1', anchor: ROOT(44) },
  ];
  const at = { 0: 5, 27: 46 };
  for (let p = 1; p <= 26; p++) at[p] = 30;
  for (const [p, h] of Object.entries(at)) claimedAt.set(Number(p), h);
  const notes = [
    { p: 0, L: 5, v: 9n, cm: CM(1), spentAt: 42 },
    { p: 1, L: 30, v: 259n, cm: CM(2), spentAt: null },
    { p: 2, L: 42, v: 4n, cm: CM(3), spentAt: null, theirs: true },
    { p: 3, L: 42, v: 4n, cm: CM(4), spentAt: null },
    { p: 4, L: 46, v: 9n, cm: CM(5), spentAt: null },
  ].filter((n) => !n.theirs);
  const obs = [];
  for (let h = 3; h <= 60; h++) {
    const cl = [];
    for (let i = 0; i <= Math.min(27, h - 3); i++) if (!(at[i] <= h)) cl.push([i, i + 3, '10']);
    const shown = notes.filter((n) => n.L <= h);
    const sums = { pending: 0n, anchoring: 0n, spendable: 0n };
    for (const n of shown) if (!(n.spentAt !== null && n.spentAt <= h)) sums[noteClass(n.L, h)] += n.v;
    obs.push({
      t: 'round', h, cl, due: null,
      claimable: String(cl.length * 10), pend: String(sums.pending), anch: String(sums.anchoring), spend: String(sums.spendable), lspend: String(sums.spendable),
      notes: shown.map((n) => [n.p, n.L, String(n.v), n.spentAt !== null && n.spentAt <= h ? n.spentAt : null, n.cm]),
    });
    if (h === 3) obs.push(claims[0], { t: 'handed', cms: [CM(1)], tip: 3 });
    if (h === 29) obs.push(claims[1], { t: 'handed', cms: [CM(2)], tip: 29 });
    if (h === 40) obs.push({ t: 'send', builtAt: 40, spent: [0], cms: [CM(3), CM(4)], amount: '4', change: '4', fee: '1' }, { t: 'handed', cms: [CM(3), CM(4)], tip: 40 });
    if (h === 44) obs.push(claims[2], { t: 'handed', cms: [CM(5)], tip: 44 });
  }
  obs.push({ t: 'final', claimed: '277', fees: '3', sent: '4', sendFee: '1', spendable: obs.at(-1).lspend });
  return obs;
}

test('the rule: a note of block L is Spendable from the first H with an anchor h % 8 == 0, h >= L, H - h >= 9', () => {
  assert.equal(firstSpendHeight(1), 17);
  assert.equal(firstSpendHeight(8), 17);
  assert.equal(firstSpendHeight(9), 25);
  assert.equal(firstSpendHeight(12), 25);
  assert.equal(firstSpendHeight(16), 25);
  for (let L = 1; L < 200; L++) {
    const H = firstSpendHeight(L);
    assert.equal(H, Math.ceil(L / 8) * 8 + 9);
    assert.equal(noteClass(L, H - 2), L + 8 <= H - 2 ? 'anchoring' : 'pending');
    assert.equal(noteClass(L, H - 1), 'spendable');
  }
});

test('a wallet that shows what the chain holds passes', () => {
  const c = chain();
  const obs = rightWallet(c);
  assert.deepEqual(refereeWallet({ follower: c.follower, wallet: {}, obs }), []);
});

const findings = (change) => {
  const c = chain();
  const obs = rightWallet(c);
  change(obs);
  return refereeWallet({ follower: c.follower, wallet: {}, obs });
};

test('a share shown Claimable a block late (on the 8-step anchor, not one confirmation) is named', () => {
  const bad = findings((obs) => {
    for (const o of obs) if (o.t === 'round') o.cl = o.cl.filter(([, h]) => h < o.h);
  });
  assert.ok(bad.some((b) => /Claimable is short of .*credited in block/.test(b)), bad.join('\n'));
});

test('a hand claim built a block after the credit, or on an older claim tree, is named', () => {
  const late = findings((obs) => {
    const c = obs.find((o) => o.how === 'hand');
    c.builtAt = 4;
  });
  assert.ok(late.some((b) => /hand claim was built at block 4; its newest share was credited in block 3/.test(b)), late.join('\n'));
  const old = findings((obs) => {
    obs.find((o) => o.how === 'hand').anchor = ROOT(0);
  });
  assert.ok(old.some((b) => /names the claim tree of block 3/.test(b)), old.join('\n'));
});

test('an automatic claim that waits past the full set, or takes fewer than 26, is named', () => {
  const waited = findings((obs) => {
    const c = obs.find((o) => o.how === 'auto');
    c.firedAt = 30;
    c.builtAt = 30;
  });
  assert.ok(waited.some((b) => /showed a full set at block 29 and claimed it only at 30/.test(b)), waited.join('\n'));
  const short = findings((obs) => {
    const c = obs.find((o) => o.how === 'auto');
    c.ps = c.ps.slice(0, 25);
  });
  assert.ok(short.some((b) => /took 25 shares, not a full set of 26/.test(b)), short.join('\n'));
});

test('a note shown Spendable a block early, or Anchoring a block late, is named', () => {
  const early = findings((obs) => {
    const o = obs.find((x) => x.t === 'round' && x.h === 39);
    o.lspend = String(BigInt(o.lspend) + BigInt(o.anch));
    o.anch = '0';
  });
  assert.ok(early.some((b) => /block 39: Spendable 268, by the rule 9/.test(b)), early.join('\n'));
  const late = findings((obs) => {
    const o = obs.find((x) => x.t === 'round' && x.h === 13);
    o.pend = o.anch;
    o.anch = '0';
  });
  assert.ok(late.some((b) => /block 13: Anchoring 0, by the rule 9/.test(b)), late.join('\n'));
});

test('a wallet left with something to claim, or with sums that do not add up, is named', () => {
  const left = findings((obs) => {
    const last = obs.filter((o) => o.t === 'round').at(-1);
    last.cl = [[27, 30, '10']];
    last.claimable = '10';
  });
  assert.ok(left.some((b) => /at the end Claimable holds 1 shares/.test(b)), left.join('\n'));
  const sums = findings((obs) => {
    obs.at(-1).fees = '2';
  });
  assert.ok(sums.some((b) => /credited 280 units .* made 277 and paid 2/.test(b)), sums.join('\n'));
  const failed = findings((obs) => {
    obs.push({ t: 'fail', msg: 'nothing was Claimable' });
  });
  assert.ok(failed.includes('the wallet test: nothing was Claimable'));
});

test('the ceiling on a node or pool coming level grows with the chain it replays, and a hang is still red', () => {
  // A node or pool takes the chain from genesis at its start. How long that may take cannot be one
  // number for every chain: the chain of one gate run is as long as its earlier layers were slow.
  assert.equal(LEVEL_MOST_MS, 180_000);
  assert.equal(levelMostMs(0), 180_000, 'never under the floor');
  assert.equal(levelMostMs(120), 180_000, 'a short chain keeps the floor');
  assert.equal(levelMostMs(176), 264_000);
  assert.equal(levelMostMs(368), 552_000, 'the chain of the run that showed the fault');
  assert.equal(levelMostMs(508), 762_000);
  assert.ok(Number.isFinite(levelMostMs(100_000)), 'a ceiling, whatever the chain');
  for (const bad of [-1, 1.5, NaN, '368', null]) assert.throws(() => levelMostMs(bad), /launch_gate_level_height/);
});
