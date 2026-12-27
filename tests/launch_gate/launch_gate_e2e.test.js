// The launch gate's end-to-end test, live on the developer network (shear-regtest-q1), with the
// real programs on loopback ports the system picks:
//
//   the Shear Sentinel node (sentinel/bin/shear-sentinel.js) with the built proof verifier and
//   ShearHash; ShearK-Miner (sheark-miner/quill/main.js) mining on it with a wallet's claim key;
//   a follower node in this process that syncs from the Sentinel and reads the chain; the wallet
//   (wallet/e2e/launch_gate_wallet_test.dart, the real wallet code headless); the pool
//   (pool/src/main.js) in front of the Sentinel.
//
// It proves, in two layers on one chain:
//   the kit layer (this file, the builder kit crypto/qr/tx_build.js and the real prover): a share
//   credited in the tip block is claimed at once and the claim is in a block at most two on; a
//   claim named on the 8-step anchor cannot hold it (qr_build_unanchored); a full set of 26 is
//   claimed the same way; a claim's note is refused on a root under nine blocks back
//   (anchor_unknown) and the newest anchor holds it from exactly the first height the rule
//   allows; it is spent, the spend lands and the change comes back; at the end nothing is left
//   to claim and the credits equal the claim notes and their levies, unit for unit;
//   the wallet layer (the wallet's own code): the same, as a user sees it, judged block by block
//   against the chain this file reads (wallet_layer.js, the referee).
//   Also: the Sentinel and the pool run the same verifier program (verifier_match.js), and a pool
//   in front of the Sentinel serves jobs on the Sentinel's chain and ShearK-Miner's shares through
//   it are credited there.
//
// It mines, proves and starts processes: a heavy run, one at a time. It needs:
//   QUILL_BINIUS_BIN       the proof program (verifier and prover), as the other real-prover tests
//   SHEAR_QR_PROVER, SHEAR_QR_WALLET_LIB   the wallet's prover and native library (wallet layer)
//   LAUNCH_GATE_FLUTTER    the flutter command (default: flutter on PATH)
// and the native modules the Sentinel needs (crypto/native/shearhash.node, the HQC module).
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import net from 'node:net';

import { honestQClaim, honestQTx, walletKeys, payTo } from '../../crypto/qr/tx_build.js';
import { openProof } from '../../crypto/qr/binius.js';
import { CLAIM_SLOTS } from '../../crypto/qr/dins.js';
import { encodePayCode } from '../../crypto/qr/pay_code.js';
import { anchorHeights } from '../../crypto/qr/ledger.js';
import { itemDigest, blockBody } from '../../crypto/qr/block.js';
import { PEER, peerFrame, peerSay } from '../../crypto/qr/peer.js';
import { Procs, MinerSlot, POOL_MAIN, startSentinel, startFollower, startProbe, regtestWallet, keptShares, until, sleep, hex } from './stack.js';
import { firstSpendHeight, claimableIn, noteClass, levelMostMs } from './rule.js';
import { runWalletLayer, refereeWallet, quiet } from './wallet_layer.js';
import { verifierMatch } from './verifier_match.js';

const BIN = process.env.QUILL_BINIUS_BIN || '';
const SHEARK_MAIN = join(POOL_MAIN, '..', '..', '..', 'sheark-miner', 'quill', 'main.js');
const FEE = 1000n;
const HOUR = 3_600_000;

// The chain begins twelve hours ago: its first block comes late, and its target falls to the
// lowest, where it stays while the test mines faster than one block in 90 seconds.
const GENESIS = new Date(Date.now() - 12 * HOUR).toISOString().slice(0, 19) + 'Z';

let dir;
let procs;
let sentinel;
let follower;
let miner;
let burner;
// The kit wallet's unspent notes when the kit layer ends, for the held part to spend.
let kitCoins = null;
const bob = walletKeys();
const facts = [];
const fact = (line) => {
  facts.push(line);
  console.log(`launch gate: ${line}`);
};

before(async () => {
  assert.ok(BIN, 'QUILL_BINIUS_BIN must name the proof program');
  dir = mkdtempSync(join(tmpdir(), 'shear-launch-gate-'));
  procs = new Procs();
  sentinel = await startSentinel(procs, { bin: BIN, dir: join(dir, 'sentinel'), genesis: GENESIS });
  const work = join(dir, 'prove');
  mkdirSync(work, { recursive: true, mode: 0o700 });
  follower = await startFollower({ bin: BIN, work, genesis: GENESIS, sentinel });
  miner = new MinerSlot(procs, sentinel.minerPort);
  burner = regtestWallet('other', dir);
});

after(async () => {
  follower?.close();
  await procs?.closeAll();
  for (const line of facts) console.log(`launch gate saw: ${line}`);
  if (procs) console.log(`launch gate: processes started and stopped: ${procs.started.map((p) => p.name).join(', ')}`);
  if (dir) rmSync(dir, { recursive: true, force: true });
});

// The proof of a built transaction, by the proof program; the miner is stopped while it runs.
const seal = (built) => follower.prover.seal(built, follower.book);

// Hand transactions to the Sentinel through its wallet port (each must be taken), wait until its
// mempool holds them, and start the miner again. Gives the tip they were handed in at.
async function handIn(txs) {
  for (let i = 0; i < txs.length; i++) {
    // The wallet port takes 4 at once, then one every 10 s (WALLET_SUBMIT).
    if (i > 0 && i % 4 === 0) await sleep(10_500);
    const r = await follower.submit(txs[i]);
    assert.deepEqual(r, { ok: true }, `the Sentinel takes the transaction (${r.reason})`);
  }
  const cms = txs.map((tx) => hex(tx.cm ?? tx.cms[0]));
  await until('the transactions in the mempool', () => cms.every((cm) => follower.inMempool(cm)), { ms: 15 * 60_000 });
  await sleep(3000);
  const tip = await follower.synced();
  await miner.resume();
  return tip;
}

const landed = (cm) => until(`the block holding ${cm.slice(0, 12)}`, () => follower.landedAt(cm), { ms: 15 * 60_000 });
const claimShares = (wallet, credits) => credits.map((c) => ({ share: { cks: wallet.cks, s: c.s, amount: c.amount }, index: c.index }));

test('the Sentinel and the pool run the same proof verifier program, byte for byte', () => {
  const r = verifierMatch({ sentinelArgs: ['--network', 'regtest', '--regtest-genesis', GENESIS, '--verifier', BIN], env: { ...process.env, SHEAR_QR_VERIFIER: process.env.SHEAR_QR_VERIFIER || BIN } });
  assert.deepEqual(r.faults, []);
  assert.equal(r.sentinel.sha256, r.pool.sha256);
  fact(`verifier sha256 ${r.sentinel.sha256} (Sentinel and pool)`);
});

test('the kit layer: claim at one confirmation, 26 at once, the 9-block anchor to the block, a spend, nothing left to claim', { timeout: 120 * 60_000 }, async () => {
  const kit = regtestWallet('kit', dir);
  const ledger = follower.node.ledger;
  const claims = [];
  await miner.run(kit);

  // 1. A share credited in the tip block, claimed at once with what else is unclaimed (fewer
  // than 26: a partial set, by hand).
  let T;
  let fresh = [];
  for (let tries = 0; fresh.length === 0; tries++) {
    assert.ok(tries < 12, 'the miner stopped on a block that credited its wallet (12 tries)');
    const kept = () => keptShares(kit);
    await until('a credit of the kit wallet in the tip block', () => {
      const top = follower.log.length - 1;
      return top > 0 && follower.log[top].credits.some((c) => kept().has(c.commitment));
    }, { ms: 30 * 60_000 });
    await miner.pause();
    T = await follower.synced();
    fresh = follower.credits(kit).filter((c) => c.h === T);
    if (fresh.length === 0) await miner.resume();
  }
  const older = follower.unclaimed(kit).filter((c) => c.h !== T);
  const partial = [...fresh, ...older].slice(0, CLAIM_SLOTS - 1);
  const shares = claimShares(kit, partial);
  assert.equal(ledger.height, T);
  assert.deepEqual(ledger.freshAnchor(), { height: T, claimSize: follower.log[T].claimSize });
  // Red proof: on the 8-step anchor (at least nine blocks back) the share of the tip block is
  // not there to claim.
  const stepped = ledger.newestAnchor();
  assert.ok(stepped !== null && stepped.height <= T - 9 && stepped.height % 8 === 0);
  assert.throws(() => honestQClaim({ ledger, shares, anchorSize: stepped.claimSize, addr: kit.keys.address(0).addr, fee: FEE, prove: openProof }), /qr_build_unanchored/);
  // The claim on the tree as the tip block left it: taken.
  const hand = seal(honestQClaim({ ledger, shares, addr: kit.keys.address(0).addr, fee: FEE, prove: openProof }));
  assert.equal(hex(hand.tx.anchor), follower.log[T].claimRoot);
  const handTip = await handIn([hand.tx]);
  assert.equal(handTip, T);
  const handL = await landed(hex(hand.tx.cm));
  assert.ok(handL <= T + 2, `the hand claim of a share credited in block ${T} is in block ${handL}, at most ${T + 2}`);
  for (const c of partial) {
    assert.ok(claimableIn(c.h, handL));
    assert.ok(follower.collected(kit, c), `the credit at ${c.index} is collected`);
  }
  const handP = follower.position(hex(hand.tx.cm));
  claims.push({ how: 'hand', L: handL, note: hand.note, position: handP, fee: FEE });
  fact(`hand claim: ${partial.length} shares (${fresh.length} credited in tip block ${T}) built at ${T}, in block ${handL}`);

  // 2. The claim's note on a root under nine blocks back: refused by the node. And the kit's own
  // spend builder will not build on any anchor the next block may use yet.
  await miner.pause();
  const t1 = await follower.synced();
  const handH = firstSpendHeight(handL);
  assert.ok(t1 + 1 < handH);
  const coin = { keys: kit.keys, note: { ...hand.note, d: kit.keys.address(0).d }, index: handP };
  const outputs = (value) => [{ addr: bob.address(0).addr, value }, { addr: kit.keys.address(1).addr, value: hand.note.value - value - FEE }];
  const amount = hand.note.value / 3n;
  assert.throws(() => honestQTx({ ledger, inputs: [coin], outputs: outputs(amount), fee: FEE, prove: openProof }), /qr_build_unanchored/);
  const young = seal(honestQTx({ ledger, inputs: [coin], outputs: outputs(amount), fee: FEE, anchorSize: ledger.tree.size, prove: openProof }));
  const refused = await follower.submit(young.tx);
  assert.deepEqual(refused, { ok: false, reason: 'anchor_unknown' }, `a spend on the root of block ${t1}, one block back`);
  fact(`spend on the root of block ${t1} (1 block back, note of block ${handL}): refused anchor_unknown`);
  await miner.resume();

  // 3. A full set of 26, claimed in the block that fills it.
  await until(`${CLAIM_SLOTS} unclaimed credits`, () => follower.unclaimed(kit).length >= CLAIM_SLOTS, { ms: 30 * 60_000 });
  await miner.pause();
  const T2 = await follower.synced();
  const full = follower.unclaimed(kit).slice(0, CLAIM_SLOTS);
  const filled = full.at(-1).h;
  const set = seal(honestQClaim({ ledger, shares: claimShares(kit, full), addr: kit.keys.address(0).addr, fee: FEE, prove: openProof }));
  assert.equal(hex(set.tx.anchor), follower.log[T2].claimRoot);
  await handIn([set.tx]);
  const setL = await landed(hex(set.tx.cm));
  assert.ok(setL <= T2 + 2, `the full set made at block ${T2} is in block ${setL}, at most ${T2 + 2}`);
  for (const c of full) assert.ok(follower.collected(kit, c));
  claims.push({ how: 'full', L: setL, note: set.note, position: follower.position(hex(set.tx.cm)), fee: FEE });
  fact(`full set: ${CLAIM_SLOTS} shares, the 26th credited in block ${filled}, built at ${T2}, in block ${setL}`);

  // 4. The hand claim's note under the newest anchor from exactly the first height the rule
  // allows: the smallest H with an anchor h, h % 8 == 0, h >= its block, H - h >= 9.
  await until(`block ${handH - 1}`, () => follower.node.height >= handH - 1, { ms: 30 * 60_000 });
  await miner.pause();
  const t3 = await follower.synced();
  for (let t = handL; t <= t3; t++) {
    const holds = follower.newestHolds(t + 1, handP);
    assert.equal(holds, t + 1 >= handH, `at block ${t + 1} the newest anchor ${holds ? 'holds' : 'does not hold'} the note of block ${handL}`);
    assert.equal(noteClass(handL, t) === 'spendable', holds);
  }
  fact(`claim note of block ${handL}: Pending to ${handL + 7}, Anchoring from ${handL + 8}, Spendable from block ${handH} (anchor ${anchorHeights(handH)[0]}); checked at every block ${handL + 1}..${t3 + 1}`);

  // 5. The spend: on the newest anchor, taken, in a block, its note spent, its change back.
  const pay = seal(honestQTx({ ledger, inputs: [coin], outputs: outputs(amount), fee: FEE, prove: openProof }));
  assert.equal(hex(pay.tx.anchor), follower.log[anchorHeights(t3 + 1)[0]].root);
  await handIn([pay.tx]);
  const payL = await landed(hex(pay.tx.cms[0]));
  assert.ok(payL <= t3 + 2, `the spend handed in at block ${t3} is in block ${payL}`);
  assert.ok(follower.spent(kit, hand.note), 'the claim note is spent');
  assert.ok(follower.position(hex(pay.tx.cms[1])) >= 0, 'the change is in the note tree');
  assert.equal(pay.notes[1].value, hand.note.value - amount - FEE);
  fact(`spend: built at ${t3}, in block ${payL}; ${amount} out, ${pay.notes[1].value} change back`);
  kitCoins = [
    { keys: kit.keys, note: { ...set.note, d: kit.keys.address(0).d }, index: follower.position(hex(set.tx.cm)) },
    { keys: kit.keys, note: { ...pay.notes[1], d: kit.keys.address(1).d }, index: follower.position(hex(pay.tx.cms[1])) },
  ];

  // 6. The end: another miner mines until no share of the kit wallet's miner can still be
  // credited; what is left is claimed. Nothing is left to claim, and every credited unit is in a
  // claim note or a claim's levy.
  await miner.switch(burner);
  await quiet(follower, kit, follower.log.length - 1);
  await miner.pause();
  await follower.synced();
  const left = follower.unclaimed(kit);
  const rest = [];
  for (let i = 0; i < left.length; i += CLAIM_SLOTS) {
    rest.push(seal(honestQClaim({ ledger, shares: claimShares(kit, left.slice(i, i + CLAIM_SLOTS)), addr: kit.keys.address(0).addr, fee: FEE, prove: openProof })));
  }
  if (rest.length > 0) {
    await handIn(rest.map((b) => b.tx));
    for (const b of rest) claims.push({ how: 'rest', L: await landed(hex(b.tx.cm)), note: b.note, fee: FEE });
  } else {
    await miner.resume();
  }
  assert.deepEqual(follower.unclaimed(kit), [], 'nothing is left to claim');
  const credited = follower.credits(kit).reduce((s, c) => s + c.amount, 0n);
  const notes = claims.reduce((s, c) => s + c.note.value, 0n);
  const fees = claims.reduce((s, c) => s + c.fee, 0n);
  assert.equal(credited, notes + fees);
  fact(`end: ${follower.credits(kit).length} credits, ${credited} units = ${notes} in ${claims.length} claim notes + ${fees} levy; nothing left to claim`);
  assert.equal(follower.fault, null);
});

test('the wallet layer: the real wallet claims at one confirmation and by itself at 26, shows Pending, Anchoring and Spendable at the rule\'s heights, spends, and ends with nothing to claim', { timeout: 150 * 60_000 }, async () => {
  assert.ok(process.env.SHEAR_QR_PROVER && process.env.SHEAR_QR_WALLET_LIB, 'SHEAR_QR_PROVER and SHEAR_QR_WALLET_LIB must be set for the wallet layer');
  const wallet = regtestWallet('wallet', dir);
  // The other miner mines while the wallet starts: the chain moves, nothing is the wallet's.
  if (miner.proc === null) await miner.run(burner);
  else if (miner.wallet !== burner) await miner.switch(burner);
  const run = await runWalletLayer({
    procs,
    sentinel,
    follower,
    miner,
    wallet,
    burner,
    payTo: encodePayCode(payTo(bob, 2)),
    ctl: join(dir, 'wallet-ctl'),
    flutter: process.env.LAUNCH_GATE_FLUTTER || 'flutter',
  });
  if (miner.proc !== null) await miner.pause();
  await follower.synced();
  const bad = refereeWallet({ follower, wallet, obs: run.obs });
  const ended = run.out.split('\n').filter((l) => /All tests passed|Some tests failed|\[E\]|Error:/.test(l)).slice(-8).join('\n');
  for (const b of bad.slice(0, 40)) console.log(`launch gate wallet: ${b}`);
  const claims = run.obs.filter((o) => o.t === 'claim').map((c) => `${c.how} ${c.ps.length} at ${c.builtAt}`);
  fact(`wallet layer: ${run.obs.filter((o) => o.t === 'round').length} blocks seen; claims: ${claims.join(', ') || 'none'}; ${bad.length} findings`);
  assert.equal(run.served, null, `the stack's side: ${run.served}`);
  assert.deepEqual(bad.slice(0, 40), [], 'the wallet as the chain has it');
  assert.equal(run.exit.code, 0, `the wallet test ended ${JSON.stringify(run.exit)}:\n${ended}\n${run.out.slice(-4000)}`);
});

// A loopback port free now (the pool's stats port must be named: it takes no 0).
const freePort = () => new Promise((done, failed) => {
  const s = net.createServer();
  s.once('error', failed);
  s.listen(0, '127.0.0.1', () => {
    const { port } = s.address();
    s.close(() => done(port));
  });
});

// The pool process: started in front of a Sentinel, with its stats port. Resolves once it says
// where it listens: { proc, port, stats }.
async function startPool(name, upstream) {
  const verifyDir = join(dir, `${name}-verify`);
  mkdirSync(verifyDir, { recursive: true, mode: 0o700 });
  const statsPort = await freePort();
  const proc = procs.spawn(process.execPath, [POOL_MAIN], {
    name,
    env: { SHEAR_NETWORK: 'shear-regtest-q1', SHEAR_SENTINEL: `127.0.0.1:${upstream.port}`, SHEAR_REGTEST_GENESIS: GENESIS, SHEAR_STRATUM: '0', SHEAR_STATS: `127.0.0.1:${statsPort}`, SHEAR_QR_VERIFIER: process.env.SHEAR_QR_VERIFIER || BIN, SHEAR_VERIFY_DIR: verifyDir },
  });
  const up = await until(`${name} listening`, () => {
    if (proc.exit !== null) throw new Error(`${name} ended: ${JSON.stringify(proc.exit)} ${proc.tail(600)}`);
    const line = proc.out().split('\n').find((l) => l.includes('"listening"'));
    return line ? JSON.parse(line) : null;
  }, { ms: 120_000 });
  return { proc, port: up.port, stats: up.stats ?? statsPort };
}

async function poolMempool(pool) {
  try {
    const res = await fetch(`http://127.0.0.1:${pool.stats}/api/mempool`, { signal: AbortSignal.timeout(5000) });
    return await res.json();
  } catch (e) {
    return { ok: false, reason: e.message };
  }
}

// Owner rule C-1264: every unconfirmed transaction reaches the other nodes and the pool
// promptly, and a node or pool that connects, or comes back, before the transaction's first
// confirmation holds it before any block. No block is mined from step 1 to step 5.
// Owner ruling C-1279 (MP-3 = A): the bound for a node or pool that starts, or comes back, counts
// from when it is level with the tip (its own status, or the pool's /api/mempool, names the tip
// the node it follows has), not from its start; no retries. The time to come level is printed,
// and must be within levelMostMs(height) (rule.js: it grows with the chain; a hang is red).
const HELD_BOUND_MS = 20_000;
// A node that comes back level with the one peer it dials, which holds n waiting transactions
// (step 3), holds the first within HELD_BOUND_MS of level and all n within heldAllBound(n,
// checkMs). It asks for them a frame at a time and checks each answer before it asks again
// (peer.js #askHeld, #heldPick, #onHeld): a spend and a claim are longer than one frame together
// (step 2b prints their sizes), so each comes in a round of its own, and each round after the
// first adds the check of what it brings (checkMs: the dearest check of these transactions, as a
// node of this process measured it in step 2b) and at most LINK_WAIT_MS: the longest the link
// waits for check time before it asks again (#askHeld, #checkTimeLeft, #checkWait). That wait
// is for its own part to come back from what one check may leave it owing, checkBurstMs at the
// most (#charge), at the part's rate: checkOutboundMsPerSec for the peers a node dials, here
// one, less the headCheckMsPerSec kept for block headers (#checkPart). (Measured, step 2b and
// run lg-diag1: the second round was asked 0 ms after the first check ended, on time the other
// side lends; so the wait is the bound, not the time a round takes.)
const LINK_WAIT_MS = PEER.checkBurstMs * 1000 / (PEER.checkOutboundMsPerSec - PEER.headCheckMsPerSec);
const heldAllBound = (n, checkMs) => HELD_BOUND_MS + (n - 1) * (checkMs + LINK_WAIT_MS);
test('C-1264: a spend and a claim handed to one node reach the others, and a node or pool that connects or comes back before their first confirmation holds them', { timeout: 90 * 60_000 }, async (t) => {
  assert.ok(kitCoins, 'step 0: the kit layer left no note to spend');
  const step = (n, what) => `step ${n}: ${what}`;
  const later = [];
  if (miner.proc !== null) await miner.pause();
  const work = join(dir, 'prove');
  const A = sentinel;
  // Every Sentinel process of this part, each start of one as its own: their logs are read at the end.
  const nodes = [A];
  // However the part ends: what each Sentinel process logged of its peers, and its last lines.
  t.after(() => {
    for (const [i, n] of nodes.entries()) {
      const lines = n.proc.out().split('\n').filter((l) => l !== '');
      const faults = lines.filter((l) => l.includes(' peer fault: '));
      console.log(`launch gate: ${n.name}#${i} logged ${faults.length} peer faults${faults.length ? `: ${faults.slice(0, 20).join(' | ')}` : ''}; last lines: ${lines.slice(-4).join(' | ')}`);
    }
  });

  // 1. B linked to A; the tip H. Four probes, level at H and holding nothing, to read B, B come
  // back, and C the way any node reads another, by the peer protocol (their times are printed, not
  // held to the bound: a probe that linked before a node held the transactions hears of them only
  // when that node tells them on), and to trace a node's own getHeld rounds on A (step 2b).
  let B = await startSentinel(procs, { bin: BIN, dir: join(dir, 'sentinel-b'), genesis: GENESIS, peers: [A.port], name: 'sentinel-b' });
  nodes.push(B);
  const H = await follower.synced();
  const tipH = follower.log[H].id;
  // A node is level when its own status names the tip H and its id (C-1279: the bound of a
  // node or pool that starts counts from then). Each comes level within levelMostMs(H) of its
  // start, or the part fails there: a hang is red. Gives when it was seen level.
  const level = async (node, what) => {
    await until(`${step(what[0], what[1])} (the ceiling: ${levelMostMs(H)} ms from its start)`, async () => {
      const s = await node.status();
      return s.height === H && s.tip === tipH;
    }, { ms: levelMostMs(H), every: 250 });
    return Date.now();
  };
  await level(B, [1, 'B level with A at the tip']);
  // (One after another, never side by side: the probes and the follower are nodes in this one
  // thread, and each checks a proof with a call that holds the thread until it is done. A probe
  // that comes level asks A for what it holds, and A asks it back at once and waits 30 s for
  // the answer (peer.js requestMs). With the others still reading the chain in the same thread,
  // that probe's turn could come later than that: A then hung up on it with `peer fault:
  // no_held`, which step 6 reads in A's log. Seen once, in a heavy run of the pool update.)
  const probes = [];
  for (const name of ['probe-b', 'probe-b-again', 'probe-c', 'probe-a-trace']) probes.push(await startProbe({ bin: BIN, work, genesis: GENESIS, syncPort: A.port, height: H, name, trace: name === 'probe-a-trace' }));
  fact(`held step 1: Sentinels A and B linked at block ${H}`);

  // 2. A spend and a claim handed to A. B holds both, the pool reads pending 2 at H.
  const ledger = follower.node.ledger;
  const coin = kitCoins[0];
  const part = coin.note.value / 4n;
  const spend = seal(honestQTx({ ledger, inputs: [coin], outputs: [{ addr: bob.address(3).addr, value: part }, { addr: coin.keys.address(4).addr, value: coin.note.value - part - FEE }], fee: FEE, prove: openProof }));
  const credits = follower.unclaimed(burner).slice(0, CLAIM_SLOTS);
  assert.ok(credits.length > 0, step(2, 'the other miner has a credit to claim'));
  const claim = seal(honestQClaim({ ledger, shares: claimShares(burner, credits), addr: burner.keys.address(0).addr, fee: FEE, prove: openProof }));
  const digests = [spend.tx, claim.tx].map((tx) => hex(itemDigest(tx, follower.book)));
  // A Sentinel process holds both when its own status reply names both as waiting (its open
  // mempool). Watched from now: when it held both, and how it stood at each poll that changed.
  // `seen`: when each digest was first named waiting (ms, clock time). `busy`: each status
  // reply that took over BUSY_MS, from when it was asked to when it came, after `from`: the
  // node's one thread was at work then (a proof check takes it whole).
  const BUSY_MS = 250;
  const watchHeld = (n, what, ms) => {
    const polls = [];
    const seen = new Map();
    const busy = [];
    const from = Date.now();
    const held = until(what, async () => {
      const asked = Date.now();
      const s = await n.status();
      const got = Date.now();
      if (got - asked > BUSY_MS) busy.push(`${asked - from}..${got - from}`);
      for (const d of digests) if (s.waiting.includes(d) && !seen.has(d)) seen.set(d, got);
      const row = `${got - from}ms h=${s.height} peers=${s.peers} waiting=${s.waiting.length}`;
      const last = polls.at(-1);
      if (last === undefined || last.slice(last.indexOf(' ')) !== row.slice(row.indexOf(' '))) polls.push(row);
      return digests.every((d) => s.waiting.includes(d)) && got;
    }, { ms, every: 100 }).catch((e) => {
      throw new Error(`${e.message}; ${n.name} as polled: ${polls.join('; ')}`);
    });
    held.catch(() => {});
    return { held, polls, seen, busy, from };
  };
  // What a probe saw, for the record; never held to the bound, and its wait never fails the part.
  const probeSaw = (probe) => until('a probe holding both', () => digests.every((d) => probe.holds(d)) && Date.now(), { ms: 3 * 60_000, every: 50 }).catch(() => null);
  const t0 = Date.now();
  for (const tx of [spend.tx, claim.tx]) assert.deepEqual(await follower.submit(tx), { ok: true }, step(2, 'A takes the transaction'));
  const atBWatch = watchHeld(B, step(2, 'B holds both'), 12 * 60_000);
  await probes[0].read(B.port);
  const probeB = probeSaw(probes[0]);
  const opened = await until(step(2, 'A opens both'), () => digests.every((d) => follower.node.mempool.entries.some((e) => e.id === d)) && Date.now(), { ms: 12 * 60_000, every: 50 });
  const atB = await atBWatch.held;
  assert.equal((await B.status()).height, H, step(2, 'no block came in'));
  const probeBAt = await probeB;
  fact(`held step 2: A opened both ${opened - t0} ms after hand-in (its own embargo); B held both (its own status) ${atB - opened} ms after A opened them, ${atB - t0} ms after hand-in`);
  fact(`held step 2: the probe linked to B held both ${probeBAt === null ? 'not within 3 min' : `${probeBAt - opened} ms after A opened them`}; B as polled: ${atBWatch.polls.join('; ')}`);
  if (atB - opened > HELD_BOUND_MS) later.push(step(2, `B held both ${atB - opened} ms after A opened them, past ${HELD_BOUND_MS} ms`));
  // (From hand-in, the time is A's own stem embargo, a random wait, mean 39 s, at most 600 s:
  // printed above, not held to the bound; see the report of this part.)
  const pool = await startPool('pool-held', A);
  // The pool, from when it says it listens: level when its /api/mempool names the tip H (its
  // node's height; the pool's answers name no tip id, and no block is made from step 1 to step
  // 5, so height H is A's tip there), which it must be within levelMostMs(H) (rule.js: the
  // pool replays the chain from genesis, so the ceiling grows with the chain; a hang is red);
  // then it holds both (pending 2 at H) within HELD_BOUND_MS of that read (C-1279). The time to
  // come level is printed.
  const read = async (n, what) => {
    const t = Date.now();
    let m = null;
    let mAt = null;
    // Each read that differs from the one before, with its time: what the pool did meanwhile.
    const seen = [];
    const take = async (ok) => {
      m = await poolMempool(pool);
      mAt = Date.now();
      const row = JSON.stringify(m);
      if (seen.at(-1)?.row !== row) seen.push({ ms: mAt - t, row });
      return ok(m);
    };
    const isLevel = (r) => r.ok === true && r.tip === H;
    const holds = (r) => isLevel(r) && r.pending === 2;
    const most = levelMostMs(H);
    const levelAt = await until(step(n, `${what}: the pool level at block ${H}`), () => take(isLevel), { ms: most, every: 250 }).then(() => mAt, () => null);
    fact(`held step ${n}: the pool came level at block ${H} ${levelAt === null ? `not within ${most} ms` : `${levelAt - t} ms after it was listening (ceiling ${most} ms)`}`);
    assert.ok(levelAt !== null, step(n, `${what}: the pool is level at block ${H} within ${most} ms of listening; read ${JSON.stringify(m)}; as read: ${seen.map((r) => `${r.ms}ms ${r.row}`).join('; ')}`));
    const heldAt = holds(m) ? mAt : await until(step(n, what), () => take(holds), { ms: HELD_BOUND_MS, every: 250 }).then(() => mAt, () => null);
    const ok = heldAt !== null && heldAt - levelAt <= HELD_BOUND_MS;
    fact(`held step ${n}: the pool read ${JSON.stringify(m)} ${heldAt === null ? `within ${HELD_BOUND_MS} ms of level` : `${heldAt - levelAt} ms after it came level (${heldAt - t} ms after it was listening)`}`);
    if (!ok) {
      later.push(step(n, `${what}: the pool read ${JSON.stringify(m)}, not pending 2 at tip ${H}, ${HELD_BOUND_MS} ms after it came level`));
      // For the record only (the bound above decides): when the pool did read pending 2 at H.
      const at = await until('the pool reading pending 2 at the tip', () => take(holds), { ms: 5 * 60_000, every: 250 }).then(() => mAt - levelAt, () => null);
      fact(`held step ${n}: (not held to the bound) the pool read pending 2 at tip ${H} ${at === null ? 'not within 5 min' : `${at} ms after it came level`}`);
    }
    fact(`held step ${n}: the pool as read: ${seen.map((r) => `${r.ms}ms ${r.row}`).join('; ')}`);
  };
  await read(2, 'the pool in front of A holds both');

  // 2b. For the record (no bound): a probe level at H, holding nothing, dials A as a node that
  // comes back does, and its own getHeld rounds are traced (stack.js traceHeld): when each is
  // asked, its answer read, its check made, the transaction taken, and the check time of its
  // link. The sizes: each transaction's held answer, against one frame.
  const sizes = [spend.tx, claim.tx].map((tx) => {
    try {
      return peerFrame(peerSay.held([blockBody([tx], follower.verifier.proofWire).items[0]])).length;
    } catch (e) {
      return `(not sized: ${e.message})`;
    }
  });
  fact(`held step 2b: a held answer of the spend is ${sizes[0]} bytes, of the claim ${sizes[1]}; one frame holds ${PEER.chunkBytes} (both in one answer: ${sizes[0] + sizes[1] <= PEER.chunkBytes})`);
  const tracer = probes[3];
  await tracer.read(A.port);
  const traced = await until('the traced probe holding both', () => digests.every((d) => tracer.holds(d)) && Date.now(), { ms: 3 * 60_000, every: 50 }).catch(() => null);
  fact(`held step 2b: the traced probe dialled A and held both ${traced === null ? 'not within 3 min' : `${traced - tracer.timeline.from} ms after it dialled`}; its rounds: ${tracer.timeline.rows.map((r) => `${r.ms}ms ${r.row}`).join('; ')}`);
  const checks = tracer.timeline.rows.map((r) => /^check \d+\.\.\d+ \((\d+) ms\)$/.exec(r.row)).filter(Boolean).map((x) => Number(x[1]));
  tracer.close();
  // (Step 3's bound is worked out from these checks: without them there is none.)
  assert.ok(traced !== null && checks.length >= digests.length, step('2b', `the traced probe held both and checked each once: ${checks.length} checks`));

  // 3. B stopped and started again on its folder: it holds both again at H.
  const stopped = await procs.stop(B.proc);
  assert.equal(stopped.code, 0, step(3, 'B stops as asked'));
  B = await startSentinel(procs, { bin: BIN, dir: join(dir, 'sentinel-b'), genesis: GENESIS, peers: [A.port], name: 'sentinel-b' });
  nodes.push(B);
  assert.equal(B.height, H, step(3, 'B comes back at the tip it had'));
  // (The probe links to B once B holds both, and C's once C does: a probe checks what it is
  // given on this process's one thread, the thread that reads the nodes' status replies, so
  // linked sooner its checks of up to some 9 s would put off the reading of B's (lg3: B read
  // holding both at 30.1 s, the probe's claim check in between); and a node that checks one
  // held transaction after another (10.4 s, step 2b) cannot finish a new link's handshake in
  // its 10 s (LINK.handshakeMs): probe-c could not link in run lg-diag1.)
  const againWatch = watchHeld(B, step(3, 'B back holds both'), 5 * 60_000);
  const bLevel = await level(B, [3, 'B back and level']);
  const again = await againWatch.held;
  assert.equal((await B.status()).height, H, step(3, 'no block came in'));
  await probes[1].read(B.port);
  const bLinked = Date.now();
  const probeAgainAt = await probeSaw(probes[1]);
  const bFirst = Math.min(...digests.map((d) => againWatch.seen.get(d)));
  const checkMs = Math.max(0, ...checks);
  const bAll = heldAllBound(digests.length, checkMs);
  fact(`held step 3: B started again came level ${bLevel - B.upAt} ms after it was up; it held the first ${bFirst - bLevel} ms after level (bound ${HELD_BOUND_MS} ms), both ${again - bLevel} ms after level (bound ${Math.round(bAll)} ms = ${HELD_BOUND_MS} + (${digests.length} - 1) x (check ${checkMs} + link wait ${Math.round(LINK_WAIT_MS)}))`);
  fact(`held step 3: B's thread at work (status replies over ${BUSY_MS} ms, ms from B up): ${againWatch.busy.map((w) => w.split('..').map((x) => Number(x) + againWatch.from - B.upAt).join('..')).join(', ') || 'none'}`);
  fact(`held step 3: the probe linked to B ${bLinked - again} ms after B held both, and held both ${probeAgainAt === null ? 'not within 3 min' : `${probeAgainAt - bLinked} ms after it linked`}; B as polled: ${againWatch.polls.join('; ')}`);
  if (bFirst - bLevel > HELD_BOUND_MS) later.push(step(3, `B back held the first ${bFirst - bLevel} ms after it came level, past ${HELD_BOUND_MS} ms`));
  if (again - bLevel > bAll) later.push(step(3, `B back held both ${again - bLevel} ms after it came level, past ${Math.round(bAll)} ms`));

  // 4. C, never linked before, dials B: it holds both at H.
  const C = await startSentinel(procs, { bin: BIN, dir: join(dir, 'sentinel-c'), genesis: GENESIS, peers: [B.port], name: 'sentinel-c' });
  nodes.push(C);
  const cWatch = watchHeld(C, step(4, 'C holds both'), 15 * 60_000);
  const cLevel = await level(C, [4, 'C level with B']);
  const atC = await cWatch.held;
  assert.equal((await C.status()).height, H, step(4, 'no block came in'));
  await probes[2].read(C.port);
  const cLinked = Date.now();
  const probeCAt = await probeSaw(probes[2]);
  const cFirst = Math.min(...digests.map((d) => cWatch.seen.get(d)));
  fact(`held step 4: C (new) came level ${cLevel - C.upAt} ms after it was up; it held the first ${cFirst - cLevel} ms after level, both ${atC - cLevel} ms after level (bound ${HELD_BOUND_MS} ms)`);
  fact(`held step 4: C's thread at work (status replies over ${BUSY_MS} ms, ms from C up): ${cWatch.busy.map((w) => w.split('..').map((x) => Number(x) + cWatch.from - C.upAt).join('..')).join(', ') || 'none'}`);
  fact(`held step 4: the probe linked to C ${cLinked - atC} ms after C held both, and held both ${probeCAt === null ? 'not within 3 min' : `${probeCAt - cLinked} ms after it linked`}; C as polled: ${cWatch.polls.join('; ')}`);
  if (atC - cLevel > HELD_BOUND_MS) later.push(step(4, `C held both ${atC - cLevel} ms after it came level, past ${HELD_BOUND_MS} ms`));

  // 5. The pool stopped and started again: pending 2 at H.
  await procs.stop(pool.proc);
  const poolAgain = await startPool('pool-held-again', A);
  pool.proc = poolAgain.proc;
  pool.port = poolAgain.port;
  pool.stats = poolAgain.stats;
  await read(5, 'the pool started again holds both');

  // 6. One block, made through the pool (ShearK-Miner on it, the node's own miner stopped): it
  // names both; the block after it holds them; every node at one tip.
  // The pool makes its job once for a tip and again at each minute's start, never at a login
  // (pool/src/shear_job.js jobCache; Owner ruling C-1244 card P1 and card K5-1). Its cost is
  // written there: a transaction that comes
  // within the minute is in the pool's jobs up to a minute later. The pool held both only
  // after it came level, so the job of this minute may name neither: the miner is started in the
  // minute after, on a job made with both held, and the pool is read to hold both still.
  const heldMinute = Math.floor(Date.now() / 60_000);
  await until(step(6, 'the minute after the pool held both'), () => Math.floor(Date.now() / 60_000) > heldMinute && Date.now() % 60_000 >= 2_000, { ms: 75_000, every: 250 });
  let before = {};
  await until(step(6, 'the pool answers'), async () => {
    before = await poolMempool(pool);
    return before.pending !== undefined;
  }, { ms: 20_000, every: 500 });
  assert.equal(before.pending, digests.length, step(6, `the pool holds both as its job of the new minute is made; read ${JSON.stringify(before)}`));
  assert.equal(before.tip, H, step(6, `no block yet; read ${JSON.stringify(before)}`));
  const rig = regtestWallet('pool-held', dir);
  const shearK = procs.fork(SHEARK_MAIN, ['--network', 'regtest', '--pool', `127.0.0.1:${pool.port}`, '--claim-key', rig.tag, '--worker', 'lg-pool-held', '--shares', rig.shares], { name: 'miner-pool-held' });
  try {
    await until(step(6, `block ${H + 2}, mined through the pool`), () => {
      if (shearK.exit !== null) throw new Error(`ShearK-Miner on the pool ended: ${shearK.tail()}`);
      return follower.node.height >= H + 2;
    }, { ms: 15 * 60_000 });
  } finally {
    await procs.stop(shearK);
    await procs.stop(pool.proc);
  }
  const tip = await follower.synced();
  const named = (follower.node.store.head(H + 1).next ?? []).map((d) => hex(d));
  for (const d of digests) assert.ok(named.includes(d), step(6, `block ${H + 1} names ${d.slice(0, 12)}`));
  assert.equal(follower.landedAt(hex(spend.tx.cms[0])), H + 2, step(6, `block ${H + 2} holds the spend`));
  assert.equal(follower.landedAt(hex(claim.tx.cm)), H + 2, step(6, `block ${H + 2} holds the claim`));
  for (const n of [A, B, C]) {
    await until(step(6, `${n.name} at block ${tip}`), async () => (await n.status()).tip === follower.log[tip].id, { ms: 5 * 60_000, every: 250 });
    assert.equal((await n.status()).halted, null, step(6, `${n.name} is not halted`));
  }
  const faults = [...follower.events, ...probes.flatMap((p) => p.events)].filter((e) => e.type === 'fault');
  assert.deepEqual(faults, [], step(6, 'no peer fault on the links the test can hear'));
  // What each Sentinel process logged of its peers (sentinel/src/sentinel.js: one line for each
  // fault, the reason and no address).
  const logged = nodes.flatMap((n, i) => n.proc.out().split('\n').filter((l) => l.includes(' peer fault: ')).map((l) => `${n.name}#${i} ${l}`));
  assert.deepEqual(logged, [], step(6, 'no Sentinel logged a peer fault'));
  fact(`held step 6: block ${H + 1} (through the pool) names both, block ${H + 2} holds both; A, B and C at block ${tip}; no Sentinel logged a peer fault`);
  for (const p of probes.slice(0, 3)) p.close();
  await procs.stop(C.proc);
  await procs.stop(B.proc);
  assert.deepEqual(later, [], 'what C-1264 asks that this stack shows is not so');
});

test('the pool in front of the Sentinel serves jobs on its chain, and ShearK-Miner\'s shares through it are credited there', { timeout: 30 * 60_000 }, async () => {
  if (miner.proc !== null) await miner.pause();
  const tip = await follower.synced();
  const verifyDir = join(dir, 'pool-verify');
  mkdirSync(verifyDir, { recursive: true, mode: 0o700 });
  const pool = procs.spawn(process.execPath, [POOL_MAIN], {
    name: 'pool',
    env: { SHEAR_NETWORK: 'shear-regtest-q1', SHEAR_SENTINEL: `127.0.0.1:${sentinel.port}`, SHEAR_REGTEST_GENESIS: GENESIS, SHEAR_STRATUM: '0', SHEAR_QR_VERIFIER: process.env.SHEAR_QR_VERIFIER || BIN, SHEAR_VERIFY_DIR: verifyDir },
  });
  const up = await until('the pool listening', () => {
    if (pool.exit !== null) throw new Error(`the pool ended: ${JSON.stringify(pool.exit)} ${pool.tail()}`);
    const line = pool.out().split('\n').find((l) => l.includes('"listening"'));
    return line ? JSON.parse(line) : null;
  }, { ms: 120_000 });
  // A worker logs in: the pool gives it a job on the Sentinel's tip once its node is there
  // (pool_syncing until then; within levelMostMs(tip), rule.js).
  const login = async () => {
    const sock = net.connect(up.port, '127.0.0.1');
    try {
      const line = await new Promise((done, failed) => {
        let text = '';
        sock.on('data', (d) => {
          text += String(d);
          if (text.includes('\n')) done(text.slice(0, text.indexOf('\n')));
        });
        sock.on('error', failed);
        sock.on('close', () => done(text));
        sock.write('{"worker":"lg-pool"}\n');
      });
      return JSON.parse(line);
    } catch (e) {
      return { ok: false, reason: e.message };
    } finally {
      sock.destroy();
    }
  };
  let said = null;
  await until('a job from the pool on the Sentinel\'s tip', async () => {
    said = await login();
    return said.ok === true && said.job?.prev === follower.log[tip].id;
  }, { ms: levelMostMs(tip), every: 3000 }).catch(() => null);
  fact(`pool login at Sentinel block ${tip}: ${said?.ok ? `job on ${said.job.prev.slice(0, 12)} (Sentinel tip ${follower.log[tip].id.slice(0, 12)})` : `refused ${said?.reason}`}`);
  assert.equal(said?.ok, true, `the pool in front of the Sentinel serves no job: ${said?.reason}`);
  assert.equal(said.job.prev, follower.log[tip].id, 'the pool\'s job is on the Sentinel\'s tip');
  // ShearK-Miner on the pool, with a wallet's claim key: its shares are credited on the
  // Sentinel's chain.
  const rig = regtestWallet('pool', dir);
  const shearK = procs.fork(SHEARK_MAIN, ['--network', 'regtest', '--pool', `127.0.0.1:${up.port}`, '--claim-key', rig.tag, '--worker', 'lg-pool', '--shares', rig.shares], { name: 'miner-pool' });
  try {
    await until('a credit of the pool miner on the Sentinel\'s chain', () => {
      if (shearK.exit !== null) throw new Error(`ShearK-Miner on the pool ended: ${shearK.tail()}`);
      return follower.credits(rig).length > 0;
    }, { ms: 20 * 60_000 });
  } finally {
    await procs.stop(shearK);
    await procs.stop(pool);
  }
  fact(`pool: ${follower.credits(rig).length} credits of ShearK-Miner's pooled shares on the Sentinel's chain`);
});
