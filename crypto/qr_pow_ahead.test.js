// Several headers' ShearHash made at once on the addon's threads (C-1117 item 9;
// docs/qr/QR-DESIGN.md section 29): the same digests as one at a time, kept so the hash gives
// them again at no cost, and nothing kept where the way is off or there is no memory for it.
// Needs the ShearHash addon (crypto/native/shearhash.node); a run without it fails. It hashes
// on several cores: run it on a heavy slot.
import test from 'node:test';
import assert from 'node:assert/strict';
import { encodeHeader, QHEADER_VERSION } from './qr/block.js';
import { shearHash, shearHashBatchNow, hashBatchNowBytes, setHashBackend, hashBackendKind, HASH_BATCH_MAX } from './shear_hash.js';
import { HASH_AHEAD, HASH_AHEAD_DROP, REAL_POW } from './qr/ledger.js';
import * as pow from './qr/pow.js';
import { shareFloorTier, shareTopTier, tierWork, meetsWork, SHARE_AHEAD } from './qr/share_dag.js';
import { ASERT_HALFLIFE_MS } from './qr/difficulty.js';
import { walletKeys, devNode, honestNodeMiner, honestDagShare, attackDagShare } from './qr/dev_kit.js';

// The light JIT gives the same digest as the interpreter, faster.
setHashBackend('jit');

// A header of its own RandomX key: the key holds the body root.
let made = 0;
const header = (nonce = 1n) => {
  made += 1;
  const bodyRoot = Buffer.alloc(48, 7);
  bodyRoot.writeUInt32BE(made, 0);
  bodyRoot.writeUInt32BE(process.pid, 4);
  return encodeHeader({ version: QHEADER_VERSION, prev: Buffer.alloc(48, 1), bodyRoot, timeMs: 1_800_000_000_000n, bits: 0x60000, nonce });
};

test('the addon makes several headers\' hashes at once, on more than one thread: the same digests as one at a time, in order', () => {
  assert.equal(hashBackendKind(), 'native', 'the ShearHash addon is built');
  const headers = Array.from({ length: 6 }, () => header());
  headers.push(Buffer.from(headers[0]));
  const digests = shearHashBatchNow(headers);
  assert.ok(Array.isArray(digests), 'the addon has the blocking batch');
  assert.equal(digests.length, headers.length);
  for (let i = 0; i < headers.length; i++) assert.deepEqual(digests[i], shearHash(headers[i]), `digest ${i}`);
  // What its threads hold is known, so that a node can see whether it has the memory.
  assert.ok(hashBatchNowBytes() >= 2 * 64 * 1024 * 1024);
  assert.ok(HASH_BATCH_MAX >= SHARE_AHEAD);
  // A bad item fails the whole batch and gives no digest.
  assert.throws(() => shearHashBatchNow([headers[0], headers[1].subarray(1)]), /128 bytes/);
  assert.throws(() => shearHashBatchNow('x'), /list/);
});

test('the proof of work has a several-core way: what it makes is kept and is the hash; it is marked on the hash and gives nothing back', () => {
  const ahead = pow.shearHashPow[HASH_AHEAD];
  assert.equal(typeof ahead, 'function');
  assert.equal(pow.shearHashPow[REAL_POW], true);
  const headers = Array.from({ length: SHARE_AHEAD }, () => header());
  const before = pow.powStats();
  assert.equal(ahead(headers), SHARE_AHEAD);
  assert.deepEqual(pow.powStats(), { ...before, hashed: before.hashed + SHARE_AHEAD, ahead: before.ahead + SHARE_AHEAD, kept: before.kept + SHARE_AHEAD });
  // Each is given again from what was kept, and is the hash made one at a time.
  for (const h of headers) assert.deepEqual(pow.shearHashPow(h), shearHash(h));
  assert.deepEqual(pow.powStats(), { ...before, hashed: before.hashed + SHARE_AHEAD, ahead: before.ahead + SHARE_AHEAD, reused: before.reused + SHARE_AHEAD, kept: before.kept + SHARE_AHEAD });
  // Kept already, or one alone, or not a header: nothing is made.
  assert.equal(ahead(headers), 0);
  assert.equal(ahead([header()]), 0);
  assert.equal(ahead([Buffer.alloc(5), 'x', null]), 0);
  assert.equal(ahead('x'), 0);
  assert.equal(pow.powStats().hashed, before.hashed + SHARE_AHEAD);
});

test('what the several-core way made and no one asked for is given back: it is kept no longer and costs a hash again; a hash that was asked for stays', () => {
  const ahead = pow.shearHashPow[HASH_AHEAD];
  const drop = pow.shearHashPow[HASH_AHEAD_DROP];
  assert.equal(typeof drop, 'function');
  const headers = Array.from({ length: SHARE_AHEAD }, () => header());
  assert.equal(ahead(headers), SHARE_AHEAD);
  const asked = pow.shearHashPow(headers[0]);
  let before = pow.powStats();
  assert.equal(drop(headers), SHARE_AHEAD - 1);
  assert.equal(pow.powStats().kept, before.kept - (SHARE_AHEAD - 1));
  // The one that was asked for is still given at no cost.
  assert.deepEqual(pow.shearHashPow(headers[0]), asked);
  assert.deepEqual([pow.powStats().hashed, pow.powStats().reused], [before.hashed, before.reused + 1]);
  // Each of the others is hashed again when it is asked for, and is then kept as any is.
  before = pow.powStats();
  assert.deepEqual(pow.shearHashPow(headers[1]), shearHash(headers[1]));
  assert.deepEqual([pow.powStats().hashed, pow.powStats().reused], [before.hashed + 1, before.reused]);
  // A hash made by itself is not given back, nor one given back already, nor what is no header.
  const alone = header();
  pow.shearHashPow(alone);
  before = pow.powStats();
  assert.equal(drop([alone, headers[0], headers[1], Buffer.alloc(5), 'x', null]), 0);
  assert.equal(drop('x'), 0);
  assert.equal(pow.powStats().kept, before.kept);
});

test('a hash made ahead that only a check which keeps nothing asked for is given back all the same: that check leaves nothing kept behind it', () => {
  const headers = [header(), header()];
  assert.equal(pow.shearHashPow[HASH_AHEAD](headers), 2);
  assert.deepEqual(pow.shearHashPow(headers[0], false), shearHash(headers[0]));
  assert.equal(pow.shearHashPow[HASH_AHEAD_DROP](headers), 2);
  const before = pow.powStats();
  pow.shearHashPow(headers[0], false);
  pow.shearHashPow(headers[0], false);
  assert.deepEqual([pow.powStats().hashed - before.hashed, pow.powStats().kept], [2, before.kept]);
});

test('the way is off where it is turned off, and where the memory for its threads is not there: each header is then hashed by itself', () => {
  const ahead = pow.shearHashPow[HASH_AHEAD];
  const kept = { ...pow.powAhead };
  try {
    // Turned off by the operator.
    pow.powAhead.env = () => ({ SHEAR_HASH_AHEAD: 'off' });
    let before = pow.powStats();
    const a = [header(), header()];
    assert.equal(ahead(a), 0);
    assert.deepEqual(pow.powStats(), before);
    // Not held yet and too little memory free: nothing is made. With enough, it is.
    // (Nor by the way that is not waited for, whose threads these are: pow.js aheadMay.)
    pow.powAhead.env = () => ({});
    pow.powAhead.held = false;
    pow.powLater.held = 0;
    pow.powAhead.spare = () => hashBatchNowBytes() + pow.AHEAD_SPARE_BYTES - 1;
    assert.equal(ahead(a), 0);
    assert.deepEqual(pow.powStats(), before);
    pow.powAhead.spare = () => hashBatchNowBytes() + pow.AHEAD_SPARE_BYTES;
    assert.equal(ahead(a), 2);
    // Once its threads hold their memory the way stays.
    assert.equal(pow.powAhead.held, true);
    pow.powAhead.spare = () => 0;
    before = pow.powStats();
    assert.equal(ahead([header(), header()]), 2);
    assert.equal(pow.powStats().ahead, before.ahead + 2);
    for (const h of a) assert.deepEqual(pow.shearHashPow(h), shearHash(h));
  } finally {
    Object.assign(pow.powAhead, kept, { held: true });
  }
});

test('a regtest node on real ShearHash checks the seats of a block through the several-core way: the same verdicts, and each seat hashed once', () => {
  const { node, clock } = devNode({ shareHash: pow.shearHashPow });
  const miner = honestNodeMiner({ node, keys: walletKeys(), clock });
  // The first block comes four hours late, so the target falls to the lowest.
  miner.mine({ timeMs: clock.ms + 2n * ASERT_HALFLIFE_MS + 90_000n });
  miner.mine();
  clock.ms = node.tip.timeMs + 90_000n;
  const made = node.candidate({ timeMs: node.tip.timeMs + 90_000n });
  // Seats mined on the bare hash, as another machine mines them: this node kept none of
  // their hashes.
  const dag = { shareHash: shearHash, bitsRule: (...a) => node.dag.bitsRule(...a), tip: node.dag.tip };
  const seat = (tier, attack) => {
    const o = { dag, keys: walletKeys(), tier, template: made.template };
    return attack ? attackDagShare(o, ...attack) : honestDagShare(o);
  };
  const floor = shareFloorTier(made.bits);
  const sorted = (list) => [...list].sort((a, b) => Buffer.compare(a.id, b.id));
  const seats = sorted(Array.from({ length: SHARE_AHEAD + 1 }, () => seat(floor)));
  let before = pow.powStats();
  const r = node.dag.checkSeats(seats.map((x) => x.wire));
  assert.equal(r.ok, true);
  // The first round was made at once, the one left over by itself, and none twice.
  assert.deepEqual([pow.powStats().ahead - before.ahead, pow.powStats().hashed - before.hashed], [SHARE_AHEAD, SHARE_AHEAD + 1]);
  for (const [i, x] of seats.entries()) {
    assert.deepEqual(r.seats[i].hash, shearHash(x.wire.header));
    assert.ok(meetsWork(r.seats[i].hash, tierWork(floor)));
  }
  // A seat that misses its work on ShearHash, among good ones, is refused where it stands.
  const bad = seat(shareTopTier(made.bits), ['work', 'unmet']);
  // (It is not the last of its round: seats come after it that were hashed ahead.)
  let mixed;
  do mixed = sorted([...Array.from({ length: SHARE_AHEAD - 1 }, () => seat(floor)), bad]);
  while (mixed.indexOf(bad) === SHARE_AHEAD - 1);
  const at = mixed.indexOf(bad);
  before = pow.powStats();
  assert.deepEqual(node.dag.checkSeats(mixed.map((x) => x.wire)), { ok: false, reason: 'seat:share_work', index: at });
  assert.equal(pow.powStats().ahead - before.ahead, SHARE_AHEAD);
  // The seats after it were hashed ahead and never checked: the node keeps no hash of them,
  // as it would keep none had it hashed one at a time, and each costs a hash when it comes
  // again. Kept, the time of that check would tell that this node had seen them.
  assert.equal(pow.powStats().kept - before.kept, at + 1);
  for (const x of mixed.slice(at + 1)) {
    const b = pow.powStats();
    pow.shearHashPow(x.wire.header);
    assert.deepEqual([pow.powStats().hashed, pow.powStats().reused], [b.hashed + 1, b.reused]);
  }
  // The node builds on the seats and takes its own block: no seat is hashed again.
  before = pow.powStats();
  const block = miner.mine({ seats });
  assert.equal(block.block.seats.length, seats.length);
  assert.equal(pow.powStats().ahead, before.ahead);
  assert.equal(miner.mine().block.shares.length, seats.length);
});
