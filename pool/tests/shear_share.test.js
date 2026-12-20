// Shear pool shares and fees. The shipped path admits a share into the node's own share
// pool. Fee rates are only the lock-book list. Size figures are read from the node.
import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { randomBytes } from 'node:crypto';
import { devNode, devShareHash } from '../../crypto/qr/dev_kit.js';
import { CLEAR_WITNESS } from '../../crypto/qr/ledger.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';
import { claimKeySecret, claimKeyTag, shareCommit } from '../../crypto/qr/dins.js';
import { QHEADER_LEN, QHEADER_VERSION, bodyRootFrom, decodeHeader, encodeHeader } from '../../crypto/qr/block.js';
import { COINBASE_LEN, POOL_FEE_RATES_BPS, coinbaseDigest, encodeCoinbase, meetsWork, shareFloorTier, shareTopTier, tierWork } from '../../crypto/qr/share_dag.js';
import { makeJob } from '../src/shear_job.js';

const ZEROS = Buffer.alloc(48);

function tagOf(keys) {
  return claimKeyTag(claimKeySecret(keys.sk, 0));
}

function buildShare({ node, tag, tier, feeBps, poolCommitment, timeMs, template, bits, nonce }) {
  const coinbase = { commitment: shareCommit(tag, randomBytes(32)), tier, feeBps, poolCommitment };
  const bodyRoot = bodyRootFrom({ ...template, coinbase: coinbaseDigest(coinbase) });
  const header = encodeHeader({ version: QHEADER_VERSION, prev: node.tip.id, bodyRoot, timeMs, bits, nonce });
  return { header, coinbase, template };
}

test('block size, claim room, epoch, and cutoff are the figures just read from the node', () => {
  const { node } = devNode();
  const first = makeJob(node);
  assert.equal(first.ok, true);
  assert.equal(first.figures.blockBytesLimit, node.ledger.blockBytesLimit());
  const anchor = node.ledger.newestAnchor();
  assert.equal(first.figures.claimRoom, anchor ? anchor.claimSize : null);
  assert.equal(first.figures.epochBlocks, node.ledger.reserve.epochBlocks);
  assert.equal(first.figures.cutoffBlocks, node.ledger.reserve.cutoffBlocks);

  const limit = node.ledger.blockBytesLimit.bind(node.ledger);
  const reserve = node.ledger.reserve;
  node.ledger.blockBytesLimit = () => limit() + 8;
  node.ledger.newestAnchor = () => ({ height: 8, size: 1, claimSize: 19, lockSize: 1 });
  // Epoch length stays a multiple of the period count, and the vote window plus the cutoff
  // still equals the epoch, so the node's own clock still accepts the candidate.
  node.ledger.reserve = {
    ...reserve,
    epochBlocks: reserve.epochBlocks + 16,
    cutoffBlocks: reserve.cutoffBlocks + 16,
  };
  const second = makeJob(node);
  assert.equal(second.ok, true);
  assert.equal(second.figures.blockBytesLimit, limit() + 8);
  assert.equal(second.figures.claimRoom, 19);
  assert.equal(second.figures.epochBlocks, node.ledger.reserve.epochBlocks);
  assert.equal(second.figures.cutoffBlocks, node.ledger.reserve.cutoffBlocks);
  assert.notEqual(second.figures.blockBytesLimit, first.figures.blockBytesLimit);
  assert.notEqual(second.figures.claimRoom, first.figures.claimRoom);
  assert.notEqual(second.figures.epochBlocks, first.figures.epochBlocks);
  assert.notEqual(second.figures.cutoffBlocks, first.figures.cutoffBlocks);
});

test('a fresh share is admitted only at the allowed fee rates, and a reused commitment or nonce is refused', async () => {
  const { openShearShares } = await import('../src/shear_share.js');
  const { node } = devNode();
  const timeMs = node.tip.timeMs + 1n;
  const made = node.candidate({ timeMs });
  assert.equal(made.ok, true);
  const bits = node.dag.bitsRule(node.dag.tip, timeMs);
  const tier = shareFloorTier(bits);
  const minerTag = tagOf(walletKeys());
  const poolKeys = walletKeys();
  const poolTag = tagOf(poolKeys);
  const dir = mkdtempSync(join(tmpdir(), 'shear-share-'));
  const desk = openShearShares({ node, dir });
  let n = 1n;
  const nonceOf = (k) => (BigInt(tier) << 56n) | BigInt(k);

  try {
    const zero = desk.openFee({ tag: poolTag, feeBps: 0 });
    assert.equal(zero.ok, true);
    assert.ok(zero.poolCommitment.equals(ZEROS));

    const solo = buildShare({
      node, tag: minerTag, tier, feeBps: 0, poolCommitment: zero.poolCommitment,
      timeMs, template: made.template, bits, nonce: nonceOf(n),
    });
    n += 1n;
    assert.equal(solo.header.length, QHEADER_LEN);
    assert.equal(encodeCoinbase(solo.coinbase).length, COINBASE_LEN);
    assert.equal(node.shareBefore(solo).ok, true);
    assert.equal(desk.admit(solo).ok, true);

    const sameNonce = buildShare({
      node, tag: minerTag, tier, feeBps: 0, poolCommitment: zero.poolCommitment,
      timeMs, template: made.template, bits, nonce: decodeHeader(solo.header).nonce,
    });
    assert.equal(node.shareBefore(sameNonce).ok, true);
    assert.equal(desk.admit(sameNonce).ok, false);

    const seen = decodeHeader(solo.header);
    const sameCommitment = {
      header: encodeHeader({ ...seen, nonce: nonceOf(n) }),
      coinbase: solo.coinbase,
      template: solo.template,
    };
    n += 1n;
    assert.equal(desk.admit(sameCommitment).ok, false);

    assert.equal(desk.admit({ ...solo, header: Buffer.alloc(10) }).ok, false);

    for (const feeBps of [1, 25, 75, 250, 1000]) {
      assert.equal(desk.openFee({ tag: poolTag, feeBps }).ok, false, String(feeBps));
    }

    const openedCommitments = new Set();
    const kept = () => readFileSync(join(dir, 'pool-fee-shares.ndjson'), 'utf8').slice(0, -1).split('\n').map((l) => JSON.parse(l));
    for (const [i, feeBps] of POOL_FEE_RATES_BPS.entries()) {
      const opened = desk.openFee({ tag: poolTag, feeBps });
      assert.equal(opened.ok, true, String(feeBps));
      assert.equal(opened.poolCommitment.length, 48);
      assert.equal(opened.poolCommitment.equals(ZEROS), false);
      const id = opened.poolCommitment.toString('hex');
      assert.equal(openedCommitments.has(id), false);
      openedCommitments.add(id);
      const share = buildShare({
        node, tag: minerTag, tier, feeBps, poolCommitment: opened.poolCommitment,
        timeMs, template: made.template, bits, nonce: nonceOf(n),
      });
      n += 1n;
      assert.equal(node.shareBefore(share).ok, true);
      assert.equal(desk.admit(share).ok, true);
      // The fee's secret is the newest line of the fee file, and no part of the share.
      const lines = kept();
      assert.equal(lines.length, i + 1);
      assert.equal(lines[i].commitment, id);
      const secret = Buffer.from(lines[i].s, 'hex');
      assert.equal(secret.length, 32);
      assert.equal(secret.equals(poolKeys.sk), false);
      assert.ok(shareCommit(poolTag, secret).equals(opened.poolCommitment));
      assert.equal(share.header.includes(secret), false);
      assert.equal(encodeCoinbase(share.coinbase).includes(secret), false);
      const again = buildShare({
        node, tag: minerTag, tier, feeBps, poolCommitment: opened.poolCommitment,
        timeMs, template: made.template, bits, nonce: nonceOf(n),
      });
      n += 1n;
      assert.equal(desk.admit(again).ok, false);
    }
    assert.equal(statSync(join(dir, 'pool-fee-shares.ndjson')).mode & 0o777, 0o600);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a stratum share that fails before its hash costs the pool no hash: a frame of any bytes cannot make it hash', async () => {
  const { openShearShares } = await import('../src/shear_share.js');
  // The developer network's hash, counted.
  let hashes = 0;
  const hash = (header) => {
    hashes += 1;
    return devShareHash(header);
  };
  Object.defineProperty(hash, CLEAR_WITNESS, { value: true });
  const { node } = devNode({ shareHash: hash });
  const job = makeJob(node);
  assert.equal(job.ok, true);
  const bits = node.dag.bitsRule(node.dag.tip, job.timeMs);
  const tier = shareFloorTier(bits);
  const dir = mkdtempSync(join(tmpdir(), 'shear-share-'));
  const desk = openShearShares({ node, dir });
  const nonceOf = (k) => (BigInt(tier) << 56n) | BigInt(k);
  const share = (k) => buildShare({
    node, tag: tagOf(walletKeys()), tier, feeBps: 0, poolCommitment: ZEROS,
    timeMs: job.timeMs, template: job.template, bits, nonce: nonceOf(k),
  });
  // As the stratum desk gives it: every share comes with the rest of its job's block.
  const sent = (s) => ({ ...s, block: job.block });
  const withHeader = (s, change) => ({ ...s, header: encodeHeader({ ...decodeHeader(s.header), ...change }) });
  try {
    const cases = [
      ['a parent this node does not hold', withHeader(share(1), { prev: Buffer.alloc(48, 9) }), 'share_stale'],
      ['a target that is not the rule\'s', withHeader(share(2), { bits: bits + 1 }), 'share_bits'],
      ['a time far ahead of the clock', withHeader(share(3), { timeMs: job.timeMs + 3_600_000n }), 'share_time_ahead'],
      ['a body root the coinbase is not under', withHeader(share(4), { bodyRoot: Buffer.alloc(48, 5) }), 'share_coinbase'],
    ];
    for (const [what, bad, reason] of cases) {
      hashes = 0;
      const r = desk.admit(sent(bad));
      assert.equal(r.ok, false, what);
      assert.equal(r.reason, reason, what);
      assert.equal(hashes, 0, `${what}: no hash`);
    }
    // Bytes that are no header at all.
    hashes = 0;
    assert.equal(desk.admit(sent({ ...share(5), header: Buffer.alloc(QHEADER_LEN, 0xff) })).ok, false);
    assert.equal(hashes, 0);
    // A share that passes all it shows without its hash is hashed and taken as before.
    hashes = 0;
    const good = share(6);
    assert.equal(desk.admit(sent(good)).ok, true);
    assert.ok(hashes >= 1);
    // The same share again is a repeat: no hash.
    hashes = 0;
    assert.equal(desk.admit(sent(good)).ok, false);
    assert.equal(hashes, 0);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a job is stamped with the node\'s clock, as a solo miner\'s search is: a block the pool finds is not timed a millisecond after its parent', () => {
  const { node, clock } = devNode();
  // A block's interval later on the clock: the job carries that time, to the rig as well.
  clock.ms = node.tip.timeMs + 90_000n;
  const job = makeJob(node);
  assert.equal(job.ok, true);
  assert.equal(job.timeMs, clock.ms);
  assert.equal(job.timeMs, node.now());
  assert.equal(job.job.timeMs, clock.ms.toString());
  // The target is the rule's at that time, not at the parent's time and a millisecond.
  assert.equal(job.job.bits, node.dag.bitsRule(node.dag.tip, clock.ms));
  // A clock that is not after the parent: a header's time is after its parent's.
  for (const behind of [node.tip.timeMs, node.tip.timeMs - 5_000n]) {
    clock.ms = behind;
    const late = makeJob(node);
    assert.equal(late.ok, true);
    assert.equal(late.timeMs, node.tip.timeMs + 1n);
  }
});

test('a fee is opened in memory: its secret is saved when a share that was worked for names it, and never for one that was not', async () => {
  const { openShearShares, FEE_SHARES_FILE } = await import('../src/shear_share.js');
  // The developer network's hash, or one that meets no target.
  let low = false;
  const hash = (header) => (low ? Buffer.alloc(32, 0xff) : devShareHash(header));
  Object.defineProperty(hash, CLEAR_WITNESS, { value: true });
  const { node } = devNode({ shareHash: hash });
  const job = makeJob(node);
  assert.equal(job.ok, true);
  const bits = node.dag.bitsRule(node.dag.tip, job.timeMs);
  // (A tier above the developer book's floor, whose work any hash meets.)
  const tier = shareFloorTier(bits) + 1;
  assert.ok(tier <= shareTopTier(bits));
  const dir = mkdtempSync(join(tmpdir(), 'shear-share-'));
  const poolTag = tagOf(walletKeys());
  const desk = openShearShares({ node, dir });
  const nonceOf = (k) => (BigInt(tier) << 56n) | BigInt(k);
  const feeShare = (k, opened) => buildShare({
    node, tag: tagOf(walletKeys()), tier, feeBps: 100, poolCommitment: opened.poolCommitment,
    timeMs: job.timeMs, template: job.template, bits, nonce: nonceOf(k),
  });
  // A share whose hash meets its tier's work, found as a miner finds it.
  const worked = (k, opened) => {
    for (let n = BigInt(k) * 100_000n; ; n += 1n) {
      const s = feeShare(n, opened);
      if (meetsWork(devShareHash(s.header), tierWork(tier))) return s;
    }
  };
  const kept = () => readFileSync(join(dir, FEE_SHARES_FILE), 'utf8').slice(0, -1).split('\n').map((l) => JSON.parse(l));
  try {
    assert.equal(FEE_SHARES_FILE, 'pool-fee-shares.ndjson');
    // Opening a fee writes nothing.
    const a = desk.openFee({ tag: poolTag, feeBps: 100 });
    assert.deepEqual(Object.keys(a), ['ok', 'feeBps', 'poolCommitment']);
    assert.deepEqual(readdirSync(dir), []);
    // A share without its work: refused as the chain refuses it, and nothing is written.
    low = true;
    assert.deepEqual(desk.admit(feeShare(1, a)), { ok: false, reason: 'share_work' });
    assert.deepEqual(readdirSync(dir), []);
    assert.equal(node.shares.all().length, 0);
    // The same fee is still open for the share that has it.
    low = false;
    assert.equal(desk.admit(worked(2, a)).ok, true);
    const lines = kept();
    assert.equal(lines.length, 1);
    assert.equal(lines[0].commitment, a.poolCommitment.toString('hex'));
    assert.ok(shareCommit(poolTag, Buffer.from(lines[0].s, 'hex')).equals(a.poolCommitment));
    assert.equal(statSync(join(dir, FEE_SHARES_FILE)).mode & 0o777, 0o600);
    // Taken once.
    assert.deepEqual(desk.admit(feeShare(3, a)), { ok: false, reason: 'pool_commitment' });
    // A fee that was dropped (its job's miner went away) is closed: no share is taken under it.
    const b = desk.openFee({ tag: poolTag, feeBps: 100 });
    desk.dropFee(b.poolCommitment);
    assert.deepEqual(desk.admit(feeShare(4, b)), { ok: false, reason: 'pool_commitment' });
    // A share held to its job's fee (as the miner port holds it): another rate, or none, is not it.
    const c = desk.openFee({ tag: poolTag, feeBps: 100 });
    const due = { feeBps: 100, poolCommitment: c.poolCommitment };
    const other = desk.openFee({ tag: poolTag, feeBps: 50 });
    const at50 = buildShare({ node, tag: tagOf(walletKeys()), tier, feeBps: 50, poolCommitment: other.poolCommitment, timeMs: job.timeMs, template: job.template, bits, nonce: nonceOf(5) });
    assert.deepEqual(desk.admit({ ...at50, fee: due }), { ok: false, reason: 'pool_fee' });
    const free = buildShare({ node, tag: tagOf(walletKeys()), tier, feeBps: 0, poolCommitment: ZEROS, timeMs: job.timeMs, template: job.template, bits, nonce: nonceOf(6) });
    assert.deepEqual(desk.admit({ ...free, fee: due }), { ok: false, reason: 'pool_fee' });
    assert.deepEqual(desk.admit({ ...feeShare(7, a), fee: due }), { ok: false, reason: 'pool_commitment' });
    assert.equal(desk.admit({ ...worked(8, c), fee: due }).ok, true);
    assert.equal(kept().length, 2);
    assert.equal(node.shares.all().length, 2);
    desk.close();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a share whose fee secret cannot be saved is not passed on', async () => {
  const { openShearShares, FEE_SHARES_FILE } = await import('../src/shear_share.js');
  const { node } = devNode();
  const job = makeJob(node);
  const bits = node.dag.bitsRule(node.dag.tip, job.timeMs);
  const tier = shareFloorTier(bits);
  const dir = mkdtempSync(join(tmpdir(), 'shear-share-'));
  const gone = join(dir, 'not-there');
  const poolTag = tagOf(walletKeys());
  const desk = openShearShares({ node, dir: gone });
  try {
    const a = desk.openFee({ tag: poolTag, feeBps: 100 });
    const share = buildShare({ node, tag: tagOf(walletKeys()), tier, feeBps: 100, poolCommitment: a.poolCommitment, timeMs: job.timeMs, template: job.template, bits, nonce: (BigInt(tier) << 56n) | 1n });
    assert.deepEqual(desk.admit(share), { ok: false, reason: 'fee_unsaved' });
    assert.equal(node.shares.all().length, 0);
    // Once the folder is there the same share is taken, and its fee's secret is kept.
    mkdirSync(gone);
    assert.equal(desk.admit(share).ok, true);
    assert.equal(readFileSync(join(gone, FEE_SHARES_FILE), 'utf8').split('\n').length, 2);
    desk.close();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
