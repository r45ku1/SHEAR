// The wallet layer of the launch-gate test, the stack's side. `flutter test` runs
// wallet/e2e/launch_gate_wallet_test.dart (the real wallet code, headless) against the Sentinel's
// wallet port while this side keeps the stack: it stops and starts the miner when the wallet
// proves (so the chain moves as it would at a block every 90 seconds, not every second), tells
// the wallet when what it handed in is in the node's mempool, and at the end lets another miner's
// blocks credit every share the wallet's miner found. Then it checks what the wallet said it
// showed, block by block, against the chain the follower read: the referee.
import { existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

import { ROOT, sleep, until, keptShares } from './stack.js';
import { noteClass } from './rule.js';
import { CLAIM_SLOTS } from '../../crypto/qr/dins.js';

const writeAtomic = (path, value) => {
  writeFileSync(`${path}.part`, JSON.stringify(value));
  renameSync(`${path}.part`, path);
};

// Blocks in a row with no credit of the wallet after which none of its miner's shares can still
// be credited: a share is credited within the share window of the blocks after it (8 + 8).
export const QUIET_BLOCKS = 24;

// Wait until QUIET_BLOCKS blocks in a row from `from` on credit no share of `wallet`.
export async function quiet(follower, wallet, from) {
  const kept = keptShares(wallet);
  await until(`${QUIET_BLOCKS} blocks with no credit of ${wallet.name}`, () => {
    const top = follower.log.length - 1;
    if (top < from + QUIET_BLOCKS) return false;
    return follower.log.slice(top - QUIET_BLOCKS + 1).every((b) => b.credits.every((c) => !kept.has(c.commitment)));
  }, { ms: 30 * 60_000 });
}

// Run the wallet layer. Resolves to { exit, out, obs, events } once the wallet's test has ended.
export async function runWalletLayer({ procs, sentinel, follower, miner, wallet, burner, payTo, ctl, flutter = 'flutter' }) {
  mkdirSync(ctl, { recursive: true });
  const events = [];
  const serve = async (r) => {
    if (r.op === 'start') {
      await miner.switch(wallet);
      return { tip: await follower.synced() };
    }
    if (r.op === 'pause') {
      await miner.pause();
      return { tip: await follower.synced() };
    }
    if (r.op === 'resume') {
      await miner.resume();
      return { tip: await follower.synced() };
    }
    if (r.op === 'handed') {
      // In the node's mempool (the follower hears it once the node has opened it), and a moment
      // more, so the miner's first job names it.
      await until(`the wallet's ${r.cms.length} transactions in the mempool`, () => r.cms.every((cm) => follower.inMempool(cm)), { ms: 15 * 60_000 });
      await sleep(3000);
      const tip = await follower.synced();
      events.push({ op: 'handed', cms: r.cms, tip });
      await miner.resume();
      return { tip };
    }
    if (r.op === 'final') {
      await miner.switch(burner);
      await quiet(follower, wallet, follower.log.length - 1);
      await miner.pause();
      return { tip: await follower.synced() };
    }
    throw new Error(`unknown request ${r.op}`);
  };
  const dart = procs.spawn(flutter, ['test', '--no-pub', '-j', '1', '-r', 'expanded', 'e2e/launch_gate_wallet_test.dart'], {
    cwd: join(ROOT, 'wallet'),
    group: true,
    name: 'wallet',
    env: {
      SHEAR_LG_WALLET_PORT: String(sentinel.walletPort),
      SHEAR_LG_SEED: wallet.seed.toString('hex'),
      SHEAR_LG_TAG: wallet.tag,
      SHEAR_LG_SHARES: wallet.shares,
      SHEAR_LG_PAY_TO: payTo,
      SHEAR_LG_CTL: ctl,
    },
  });
  let n = 1;
  let served = null;
  while (dart.exit === null) {
    const req = join(ctl, `req-${n}.json`);
    if (!existsSync(req)) {
      await sleep(200);
      continue;
    }
    const r = JSON.parse(readFileSync(req, 'utf8'));
    let answer;
    try {
      answer = { ok: true, ...(await serve(r)) };
    } catch (e) {
      served ??= `${r.op}: ${e.message}`;
      answer = { ok: false, error: e.message };
    }
    writeAtomic(join(ctl, `ack-${n}.json`), answer);
    n += 1;
  }
  const obsFile = join(ctl, 'obs.jsonl');
  const obs = existsSync(obsFile) ? readFileSync(obsFile, 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l)) : [];
  return { exit: dart.exit, out: dart.out(), obs, events, served };
}

// The referee: what the wallet showed at each block it read, against the chain. Gives a list of
// what does not hold (empty when all of it holds).
export function refereeWallet({ follower, wallet, obs }) {
  const bad = [];
  const say = (ok, what) => {
    if (!ok) bad.push(what);
  };
  const credits = follower.credits(wallet);
  const byIndex = new Map(credits.map((c) => [c.index, c]));
  const rounds = obs.filter((o) => o.t === 'round');
  const claims = obs.filter((o) => o.t === 'claim');
  const handed = obs.filter((o) => o.t === 'handed');
  const sends = obs.filter((o) => o.t === 'send');
  const final = obs.find((o) => o.t === 'final');
  for (const f of obs.filter((o) => o.t === 'fail')) bad.push(`the wallet test: ${f.msg}`);
  say(rounds.length > 0, 'the wallet showed no block');
  say(final !== undefined, 'the wallet did not reach its end');

  // Where each claim landed, and which credits it collected there.
  const collectedAt = new Map();
  for (const c of claims) {
    c.L = follower.landedAt(c.cm);
    say(c.L !== null, `the ${c.how} claim (${c.ps.length} shares) is not on the chain`);
    if (c.L === null) continue;
    for (const p of c.ps) {
      say(byIndex.has(p), `the ${c.how} claim names claim-tree place ${p}, which is no credit of this wallet`);
      collectedAt.set(p, c.L);
    }
  }

  // 1. Claimable at one confirmation: at every block the wallet read, its Claimable shares are
  // exactly its credits in that block and before that no landed claim had collected.
  for (const o of rounds) {
    const want = credits.filter((c) => c.h <= o.h && !(collectedAt.get(c.index) <= o.h)).map((c) => c.index);
    const got = o.cl.map(([p]) => p).sort((a, b) => a - b);
    if (JSON.stringify(got) !== JSON.stringify(want)) {
      const missing = want.filter((p) => !got.includes(p)).map((p) => `${p} (credited in block ${byIndex.get(p).h})`);
      const extra = got.filter((p) => !want.includes(p));
      bad.push(`block ${o.h}: Claimable is short of ${missing.join(', ') || 'nothing'} and holds ${extra.join(', ') || 'nothing'} more`);
      continue;
    }
    for (const [p, h, a] of o.cl) say(byIndex.get(p).h === h && String(byIndex.get(p).amount) === a, `block ${o.h}: Claimable says share ${p} is of block ${h}, ${a} units`);
  }

  // 2. The hand claim: built in the block that credited a share of it, named the claim tree that
  // block left, and was in a block at most two after.
  for (const c of claims.filter((x) => x.how === 'hand')) {
    const C = Math.max(...c.ps.map((p) => byIndex.get(p)?.h ?? -1));
    const tip = handed.find((x) => x.cms.includes(c.cm))?.tip;
    say(C === c.builtAt, `the hand claim was built at block ${c.builtAt}; its newest share was credited in block ${C}`);
    say(follower.log[c.builtAt]?.claimRoot === c.anchor, `the hand claim names the claim tree of block ${c.builtAt} (one confirmation)`);
    say(c.L !== null && c.L <= C + 2, `the hand claim of a share credited in block ${C} is in block ${c.L} (at most ${C + 2})`);
    say(tip === c.builtAt, `the hand claim was handed in at block ${tip}, built at ${c.builtAt}`);
  }

  // 3. The automatic claim: a full set, made in the very block whose credit filled it.
  const autos = claims.filter((x) => x.how === 'auto');
  say(autos.length === 1, `one automatic claim was made (${autos.length})`);
  for (const c of autos) {
    say(c.ps.length === CLAIM_SLOTS, `the automatic claim took ${c.ps.length} shares, not a full set of ${CLAIM_SLOTS}`);
    say(c.due === CLAIM_SLOTS, `the claim rule said ${c.due} shares were due when the automatic claim was made`);
    // It waited for nothing: the last block the wallet showed before it was made had no full
    // set, and the first that had one is the block it was made at (or a block the wallet read
    // within the same look, which it showed after).
    const uncollected = (o) => o.cl.filter(([p]) => !(collectedAt.get(p) <= o.h)).length;
    const handL = Math.max(...claims.filter((x) => x.how === 'hand').map((x) => x.L ?? 0));
    const before = rounds.filter((o) => o.h >= handL && o.h < c.firedAt).at(-1);
    const first = rounds.find((o) => o.h >= handL && uncollected(o) >= CLAIM_SLOTS);
    say(before === undefined || uncollected(before) < CLAIM_SLOTS, `the wallet showed a full set at block ${before?.h} and claimed it only at ${c.firedAt}`);
    say(first !== undefined && first.h >= c.firedAt, `the automatic claim was made at block ${c.firedAt}; the wallet showed the set full first at block ${first?.h}`);
    const credited = Math.max(...c.ps.map((p) => byIndex.get(p)?.h ?? Infinity));
    say(c.firedAt >= credited, `the automatic claim at block ${c.firedAt} holds a share credited in block ${credited}`);
    say(follower.log[c.builtAt]?.claimRoot === c.anchor, `the automatic claim names the claim tree of block ${c.builtAt}`);
  }

  // 4. Pending, Anchoring and Spendable, at every block, note by note, by the rule.
  for (const o of rounds) {
    const sums = { pending: 0n, anchoring: 0n, spendable: 0n };
    for (const [, L, v, spentAt] of o.notes) {
      if (spentAt !== null && spentAt <= o.h) continue;
      sums[noteClass(L, o.h)] += BigInt(v);
    }
    say(String(sums.pending) === o.pend, `block ${o.h}: Pending ${o.pend}, by the rule ${sums.pending}`);
    say(String(sums.anchoring) === o.anch, `block ${o.h}: Anchoring ${o.anch}, by the rule ${sums.anchoring}`);
    say(String(sums.spendable) === o.lspend, `block ${o.h}: Spendable ${o.lspend}, by the rule ${sums.spendable}`);
  }
  // Each claim's note is the wallet's from the block the claim went in.
  for (const c of claims) {
    const seen = rounds.find((o) => o.notes.some((n) => n[4] === c.cm));
    say(seen !== undefined, `the note of the ${c.how} claim never showed in the wallet`);
    const n = seen?.notes.find((x) => x[4] === c.cm);
    say(n !== undefined && n[1] === c.L && n[2] === c.value, `the note of the ${c.how} claim is of block ${n?.[1]} (${n?.[2]}); the claim went in at ${c.L} (${c.value})`);
    say(seen === undefined || seen.h >= c.L, `the note of the ${c.how} claim showed before its block`);
  }

  // 5. The send: in a block, its coins spent there, its change back.
  say(sends.length === 1, `one send was made (${sends.length})`);
  for (const s of sends) {
    const L = follower.landedAt(s.cms[0]);
    say(L !== null, 'the send is not on the chain');
    const after = rounds.filter((o) => L !== null && o.h >= L).at(-1);
    say(after !== undefined, 'the wallet showed no block after the send');
    if (!after) continue;
    for (const p of s.spent) {
      const n = after.notes.find((x) => x[0] === p);
      say(n !== undefined && n[3] === L, `the coin at ${p} the send spent is marked spent at ${n?.[3]}; the send went in at ${L}`);
    }
    if (s.change !== '0') say(after.notes.some((x) => s.cms.includes(x[4]) && x[2] === s.change), 'the change of the send came back to the wallet');
  }

  // 6. The end: nothing Claimable, nothing waiting, every mined unit claimed into Spendable.
  const last = rounds.at(-1);
  if (final && last) {
    say(last.cl.length === 0 && last.claimable === '0', `at the end Claimable holds ${last.cl.length} shares (${last.claimable})`);
    say(last.pend === '0' && last.anch === '0', `at the end Pending is ${last.pend} and Anchoring ${last.anch}`);
    say(last.lspend === final.spendable, `at the end the wallet shows Spendable ${last.lspend}, its end line ${final.spendable}`);
    const minted = credits.reduce((s, c) => s + c.amount, 0n);
    say(minted === BigInt(final.claimed) + BigInt(final.fees), `the chain credited ${minted} units to this wallet's shares; its claims made ${final.claimed} and paid ${final.fees}`);
    say(BigInt(last.lspend) === BigInt(final.claimed) - BigInt(final.sent) - BigInt(final.sendFee), 'Spendable is every claimed unit less the send and its levy');
    for (const c of credits) say(follower.collected(wallet, c), `the credit at ${c.index} (block ${c.h}) was never claimed`);
  }
  return bad;
}
