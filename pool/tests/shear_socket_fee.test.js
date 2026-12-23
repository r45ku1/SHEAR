// On the developer book: a fee share pays the pool, a solo share pays none, and the
// honest builder spends exactly the solo credit.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { mkdtempSync, readFileSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { decodeHeader, headerId } from '../../crypto/qr/block.js';
import { honestQClaim, honestQTx } from '../../crypto/qr/dev_kit.js';
import { claimKeySecret, claimKeyTag, shareCommit } from '../../crypto/qr/dins.js';
import { QR_REGTEST_NAME } from '../../crypto/qr/params.js';
import { creditByWork } from '../../crypto/qr/payout.js';
import { WINDOW_BLOCKS, blockWork, meetsWork, shareFloorTier, shareTopTier, tierWork } from '../../crypto/qr/share_dag.js';
import { honestNodeBlock, settleNode, walletKeys } from '../../crypto/qr/tx_build.js';

const FEE_BPS = 100;

function readLine(sock) {
  return new Promise((resolve, reject) => {
    let buf = '';
    const timer = setTimeout(() => {
      cleanup();
      reject(new Error('share_reply_timeout'));
    }, 60000);
    function onData(chunk) {
      buf += chunk.toString('utf8');
      const nl = buf.indexOf('\n');
      if (nl < 0) return;
      cleanup();
      resolve(buf.slice(0, nl));
    }
    function onClose() {
      cleanup();
      reject(new Error('share_socket_closed'));
    }
    function onError(err) {
      cleanup();
      reject(err);
    }
    function cleanup() {
      clearTimeout(timer);
      sock.off('data', onData);
      sock.off('close', onClose);
      sock.off('error', onError);
    }
    sock.on('data', onData);
    sock.on('close', onClose);
    sock.on('error', onError);
  });
}

function connected(port) {
  return new Promise((resolve, reject) => {
    const sock = net.connect({ host: '127.0.0.1', port });
    sock.once('connect', () => resolve(sock));
    sock.once('error', reject);
  });
}

function hasLeaf(node, cm) {
  const row = node.ledger.tree.done[0];
  if (!row) return false;
  return row.some((leaf) => Buffer.isBuffer(leaf) && leaf.equals(cm));
}

function mineOne(live, keys) {
  assert.ok(live.clock, 'pool_clock');
  const timeMs = live.node.tip.timeMs + 1000n;
  live.clock.ms = timeMs;
  const tier = shareTopTier(live.node.dag.bitsRule(live.node.tip, timeMs));
  const made = honestNodeBlock({ node: live.node, keys, timeMs, pool: true, tier });
  // The pay window is the DAG's statement for this block. The check changes nothing,
  // and it reads the share block, not the transaction list.
  const { txs: _txs, ...shareBlock } = made.block;
  const preview = live.node.dag.checkBlock(shareBlock);
  assert.equal(preview.ok, true, preview.reason);
  const accepted = live.node.acceptBlock(made.block);
  assert.equal(accepted.ok, true, accepted.reason);
  return { accepted, txs: made.txs, window: preview.pay.window };
}

function creditsFor(list, commitment) {
  return list.filter((m) => m.commitment.equals(commitment));
}

// A mined share that is not the block as well, its bytes given to `send`. On this book a share's
// work meets the block's one time in sixty-four, and such a share is the header of the block:
// what is asked of a share below is asked of one that is a share only. `mine(send)` mines one.
function shareOnly(hash, mine, send = () => {}) {
  for (;;) {
    let bytes = null;
    const share = mine((b) => { bytes = b; });
    if (!meetsWork(hash(share.header), blockWork(decodeHeader(share.header).bits))) {
      send(bytes);
      return share;
    }
  }
}

async function loginShare(port, worker, mine) {
  const sock = await connected(port);
  const loginWait = readLine(sock);
  sock.write(`{"worker":"${worker}"}\n`);
  const login = JSON.parse(await loginWait);
  assert.equal(login.ok, true);
  const replyWait = readLine(sock);
  const share = mine(login.job, (bytes) => sock.write(bytes));
  const reply = JSON.parse(await replyWait);
  sock.destroy();
  assert.equal(reply.ok, true, reply.reason);
  return share;
}

// The job of a login, and nothing sent on it.
async function loginJob(port, worker) {
  const sock = await connected(port);
  const loginWait = readLine(sock);
  sock.write(`{"worker":"${worker}"}\n`);
  const login = JSON.parse(await loginWait);
  sock.destroy();
  assert.equal(login.ok, true);
  return login.job;
}

test('a fee share pays the pool, a solo share pays none, and a send spends that credit', async () => {
  const { mineShearShare } = await import('../../sheark-miner/shear_mine.mjs');
  const { startShearPool } = await import('../src/shear_boot.js');
  const minerKeys = walletKeys();
  const poolKeys = walletKeys();
  const blockKeys = walletKeys();
  const minerCks = claimKeySecret(minerKeys.sk, 0);
  const minerTag = claimKeyTag(minerCks);
  const poolTag = claimKeyTag(claimKeySecret(poolKeys.sk, 0));
  const dir = mkdtempSync(join(tmpdir(), 'shear-socket-fee-'));
  const live = await startShearPool({ book: QR_REGTEST_NAME, dir, fee: { tag: poolTag, feeBps: FEE_BPS } });
  try {
    assert.ok(live.desk, 'pool_desk');
    // The pool opens its fee for each job: the job names it, and the share takes it from there.

    const hash = (header) => live.node.dag.shareHash(header);
    const feeShare = await loginShare(live.port, 'rig-fee', (job, send) => shareOnly(hash, (keep) => mineShearShare({
      job,
      tag: minerTag,
      tier: shareFloorTier(job.bits),
      feeBps: job.feeBps,
      poolCommitment: Buffer.from(job.poolCommitment, 'hex'),
      dir,
      send: keep,
    }), send));
    assert.equal(feeShare.coinbase.feeBps, FEE_BPS);
    // A share that pays no pool reaches the node by another way than this pool's miner
    // port, which takes only shares at its own fee.
    const soloJob = await loginJob(live.port, 'rig-solo');
    const soloShare = shareOnly(hash, (keep) => mineShearShare({ job: soloJob, tag: minerTag, tier: shareFloorTier(soloJob.bits), feeBps: 0, poolCommitment: Buffer.alloc(48), dir, send: keep }));
    assert.equal(live.node.submitShare({ header: soloShare.header, coinbase: soloShare.coinbase, template: soloShare.template }).ok, true);
    // The pool's secret for its fee: the one line of its fee file, which only the owner reads.
    const feeFile = join(dir, 'pool-fee-shares.ndjson');
    const feeKept = readFileSync(feeFile, 'utf8').slice(0, -1).split('\n').map((l) => JSON.parse(l));
    assert.equal(feeKept.length, 1);
    assert.equal(feeKept[0].commitment, feeShare.coinbase.poolCommitment.toString('hex'));
    assert.equal(statSync(feeFile).mode & 0o777, 0o600);
    const poolSecret = Buffer.from(feeKept[0].s, 'hex');
    assert.equal(poolSecret.length, 32);
    assert.equal(live.node.shares.has(headerId(feeShare.header)), true);
    assert.equal(live.node.shares.has(headerId(soloShare.header)), true);
    assert.equal(feeShare.header.includes(poolSecret), false);
    assert.equal(soloShare.coinbase.feeBps, 0);
    assert.ok(soloShare.coinbase.poolCommitment.equals(Buffer.alloc(48)));

    const matured = [];
    let feeMiner = [];
    let feePool = [];
    let solo = [];
    // The most one weight can pay: the block total over the window weight, plus one rho.
    let unitCap = 0n;
    // Each share's credit is the sum of its own window rows. The pool's fee is the
    // floor taken inside each of those rows, and the solo share contributes none of it.
    let owedMiner = 0n;
    let owedPool = 0n;
    let owedSolo = 0n;
    for (let i = 0; i < 32 && (feeMiner.length !== 1 || feePool.length !== 1 || solo.length !== 1); i++) {
      const mined = mineOne(live, blockKeys);
      const bits = live.node.tip.bits;
      const top = tierWork(shareTopTier(bits));
      const all = top * WINDOW_BLOCKS * blockWork(bits);
      const one = mined.accepted.total.total / all + 1n;
      if (one > unitCap) unitCap = one;
      const owed = creditByWork(mined.accepted.total.total, mined.window);
      for (let w = 0; w < owed.length; w++) {
        const row = owed[w];
        if (row.commitment.equals(feeShare.coinbase.commitment)) {
          const fee = (row.amount * BigInt(mined.window[w].feeBps)) / 10_000n;
          owedMiner += row.amount - fee;
          owedPool += fee;
        } else if (row.commitment.equals(soloShare.coinbase.commitment)) {
          owedSolo += row.amount;
        }
      }
      matured.push(...mined.accepted.matured);
      feeMiner = creditsFor(matured, feeShare.coinbase.commitment);
      feePool = creditsFor(matured, feeShare.coinbase.poolCommitment);
      solo = creditsFor(matured, soloShare.coinbase.commitment);
    }
    assert.equal(feeMiner.length, 1, 'fee_miner');
    assert.equal(feePool.length, 1, 'fee_pool');
    assert.equal(solo.length, 1, 'solo');
    assert.equal(feeMiner[0].amount, owedMiner, 'fee_miner_exact');
    assert.equal(feePool[0].amount, owedPool, 'fee_pool_exact');
    assert.equal(solo[0].amount, owedSolo, 'solo_exact');
    assert.equal(creditsFor(matured, Buffer.alloc(48)).length, 0);
    const total = feeMiner[0].amount + feePool[0].amount;
    // The fee is taken inside each window, so the rho the pool receives is the sum of
    // those floors: at most the single division of the whole credit, and short by less
    // than one rho per window.
    const once = (total * BigInt(FEE_BPS)) / 10_000n;
    assert.ok(feePool[0].amount > 0n);
    assert.ok(feePool[0].amount <= once);
    assert.ok(once - feePool[0].amount < WINDOW_BLOCKS);
    assert.ok(feeMiner[0].amount > feePool[0].amount);
    // The two floor shares are committed together, in share-id order, so the
    // greater id is the later unit. It stays within one weight above the
    // earlier unit. Two weights under the later credit would put it a weight
    // below the earlier credit, and the absolute gap would match the honest pair.
    const order = Buffer.compare(headerId(soloShare.header), headerId(feeShare.header));
    assert.notEqual(order, 0);
    const later = order > 0 ? solo[0].amount : total;
    const earlier = order > 0 ? total : solo[0].amount;
    const room = unitCap + WINDOW_BLOCKS;
    assert.ok(later + WINDOW_BLOCKS > earlier, `solo_order ${later} ${earlier}`);
    assert.ok(later < earlier + room, `solo_gross ${solo[0].amount} ${total} ${room}`);

    const claimAnchor = () => (live.node.ledger.newestAnchor() ?? { claimSize: 0 }).claimSize;
    if ([feeMiner[0], feePool[0], solo[0]].some((c) => c.index >= claimAnchor())) {
      settleNode(live.node, () => mineOne(live, blockKeys));
    }
    const claimLevy = 1n;
    const claimOf = (keys, cks, secret, credit, addr) => {
      const claim = honestQClaim({
        ledger: live.node.ledger,
        shares: [{ share: { cks, s: secret, amount: credit.amount }, index: credit.index }],
        addr,
        fee: claimLevy,
      });
      assert.equal(claim.note.value, credit.amount - claimLevy);
      assert.equal(hasLeaf(live.node, claim.tx.cm), false);
      assert.equal(live.node.submitTx(claim.tx).ok, true);
      assert.equal(hasLeaf(live.node, claim.tx.cm), false);
      return claim;
    };
    const feeSecret = readFileSync(join(dir, `${feeShare.coinbase.commitment.toString('hex')}.secret`));
    const soloSecret = readFileSync(join(dir, `${soloShare.coinbase.commitment.toString('hex')}.secret`));
    const soloClaim = claimOf(minerKeys, minerCks, soloSecret, solo[0], minerKeys.address(0).addr);
    claimOf(minerKeys, minerCks, feeSecret, feeMiner[0], minerKeys.address(1).addr);
    claimOf(poolKeys, claimKeySecret(poolKeys.sk, 0), poolSecret, feePool[0], poolKeys.address(0).addr);

    const wanted = new Map([
      [soloClaim.tx.cm.toString('hex'), null],
    ]);
    let noteIndex = null;
    for (let i = 0; i < 8 && noteIndex === null; i++) {
      const mined = mineOne(live, blockKeys);
      mined.txs.forEach((tx, at) => {
        if (!tx || !tx.cm) return;
        const id = tx.cm.toString('hex');
        if (wanted.has(id) && wanted.get(id) === null) noteIndex = mined.accepted.positions[at][0];
      });
    }
    assert.equal(typeof noteIndex, 'number');
    const noteAnchor = () => (live.node.ledger.newestAnchor() ?? { size: 0 }).size;
    if (noteIndex >= noteAnchor()) settleNode(live.node, () => mineOne(live, blockKeys));
    assert.ok(noteIndex < noteAnchor());

    const { d } = minerKeys.address(0);
    const note = { ...soloClaim.note, d };
    const spendFee = 1n;
    const spendable = note.value - spendFee;
    const half = spendable / 2n;
    const send = honestQTx({
      ledger: live.node.ledger,
      inputs: [{ keys: minerKeys, note, index: noteIndex }],
      fee: spendFee,
      outputs: [
        { addr: blockKeys.address(0).addr, value: half },
        { addr: minerKeys.address(2).addr, value: spendable - half },
      ],
    });
    const spent = send.notes.reduce((sum, n) => sum + n.value, 0n) + send.tx.fee;
    assert.equal(spent, note.value);
    assert.equal(note.value + claimLevy, solo[0].amount);
    assert.equal(hasLeaf(live.node, send.tx.cms[0]), false);
    assert.equal(live.node.submitTx(send.tx).ok, true);
    for (let i = 0; i < 6 && !hasLeaf(live.node, send.tx.cms[0]); i++) mineOne(live, blockKeys);
    assert.equal(hasLeaf(live.node, send.tx.cms[0]), true);
  } finally {
    rmSync(dir, { recursive: true, force: true });
    await live.close();
  }
});

test('the pool process opens a fee from a directory and a public tag', async () => {
  const { spawn } = await import('node:child_process');
  const { readdirSync } = await import('node:fs');
  const { dirname } = await import('node:path');
  const { fileURLToPath } = await import('node:url');
  const { mineShearShare } = await import('../../sheark-miner/shear_mine.mjs');
  const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');
  const dir = mkdtempSync(join(tmpdir(), 'shear-process-fee-'));
  const tag = claimKeyTag(claimKeySecret(walletKeys().sk, 0));
  const child = spawn(process.execPath, ['pool/src/main.js'], {
    cwd: repo,
    env: {
      ...process.env,
      SHEAR_NETWORK: QR_REGTEST_NAME,
      SHEAR_STRATUM: '0',
      SHEAR_FEE_DIR: dir,
      SHEAR_FEE_TAG: tag.toString('hex'),
      SHEAR_FEE_BPS: String(FEE_BPS),
    },
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  let out = '';
  let err = '';
  child.stdout.on('data', (c) => { out += c.toString('utf8'); });
  child.stderr.on('data', (c) => { err += c.toString('utf8'); });
  try {
    const line = await new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error('boot_timeout')), 15000);
      const take = () => {
        if (!out.includes('\n')) return false;
        clearTimeout(timer);
        resolve(JSON.parse(out.slice(0, out.indexOf('\n'))));
        return true;
      };
      if (take()) return;
      child.stdout.on('data', take);
      child.on('exit', (code) => {
        if (take()) return;
        clearTimeout(timer);
        reject(new Error(`boot_exit_${code}:${err}`));
      });
    });
    assert.equal(line.event, 'listening');
    // A pool that has given no job has opened no fee, and has nothing of one on disk.
    assert.deepEqual(readdirSync(dir), []);
    const sock = await connected(line.port);
    try {
      const loginWait = readLine(sock);
      sock.write('{"worker":"rig-fee"}\n');
      const login = JSON.parse(await loginWait);
      assert.equal(login.ok, true);
      // The job names the fee the process was started with, under a pool commitment of its own.
      assert.equal(login.job.feeBps, FEE_BPS);
      const poolCommitment = Buffer.from(login.job.poolCommitment, 'hex');
      assert.equal(poolCommitment.length, 48);
      const replyWait = readLine(sock);
      mineShearShare({
        job: login.job,
        tag: claimKeyTag(claimKeySecret(walletKeys().sk, 1)),
        tier: shareFloorTier(login.job.bits),
        feeBps: FEE_BPS,
        poolCommitment,
        dir,
        send: (bytes) => sock.write(bytes),
      });
      const reply = JSON.parse(await replyWait);
      assert.equal(reply.ok, true, reply.reason);
      // The fee's secret is in the fee folder, under the tag the process was given.
      const feeFile = join(dir, 'pool-fee-shares.ndjson');
      const kept = readFileSync(feeFile, 'utf8').slice(0, -1).split('\n').map((l) => JSON.parse(l));
      assert.equal(kept.length, 1, 'fee_secret');
      assert.equal(kept[0].commitment, login.job.poolCommitment);
      assert.ok(shareCommit(tag, Buffer.from(kept[0].s, 'hex')).equals(poolCommitment));
      assert.equal(statSync(feeFile).mode & 0o777, 0o600);
    } finally {
      sock.destroy();
    }
  } finally {
    child.kill('SIGTERM');
    rmSync(dir, { recursive: true, force: true });
  }
});

test('the pool process takes SHEAR_FEE_BPS only as one of the rates, written plainly', async () => {
  const { spawn } = await import('node:child_process');
  const { dirname } = await import('node:path');
  const { fileURLToPath } = await import('node:url');
  const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');
  const dir = mkdtempSync(join(tmpdir(), 'shear-process-fee-'));
  const tag = claimKeyTag(claimKeySecret(walletKeys().sk, 0));
  // What the process says first: its listening line, or its refusal and exit code.
  const run = (bps) => new Promise((resolve) => {
    const child = spawn(process.execPath, ['pool/src/main.js'], {
      cwd: repo,
      env: { ...process.env, SHEAR_NETWORK: QR_REGTEST_NAME, SHEAR_STRATUM: '0', SHEAR_FEE_DIR: dir, SHEAR_FEE_TAG: tag.toString('hex'), SHEAR_FEE_BPS: bps },
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    let out = '';
    let err = '';
    child.stderr.on('data', (c) => { err += c.toString('utf8'); });
    child.stdout.on('data', (c) => {
      out += c.toString('utf8');
      if (out.includes('\n')) child.kill('SIGTERM');
    });
    // (The last line it wrote: the hash addon may say a line of its own before it.)
    child.on('exit', (code) => resolve({ listening: out.includes('"listening"'), code, err: err.trim().split('\n').pop() }));
  });
  try {
    for (const bps of ['1e2', '100.0', ' 100', '100 ', '0x64', '+100', '0100', '75', '250', '-100', 'one']) {
      assert.deepEqual(await run(bps), { listening: false, code: 1, err: 'fee_unopened' }, JSON.stringify(bps));
    }
    for (const bps of ['50', '100', '150', '200']) assert.equal((await run(bps)).listening, true, bps);
    // 0 is a pool without a fee.
    assert.equal((await run('0')).listening, true);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
