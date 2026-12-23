// One proof of work, one hash (crypto/qr/node.js, C-853 item 11). The proof-of-work hash of a
// header is the dear part of every check of a header or a share, and it is the same whenever
// it is made. A node makes it once: a block that comes does not make it hash the shares it
// holds again, a chain it syncs is hashed when its headers are checked and not again when
// its blocks are applied, and a block told by its header first is hashed once.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { HASH_MEMO } from './qr/node.js';
import { CLEAR_WITNESS, HASH_ANEW } from './qr/ledger.js';
import { walletKeys, devNode, devShareHash, honestNodeBlock, honestNodeMiner, honestDagShare, honestQClaim, referenceVerifyClaim } from './qr/dev_kit.js';

// A node that counts the hashes it makes.
function counting(opts = {}) {
  const hashes = { n: 0, fail: false };
  const made = devNode({
    ...opts,
    shareHash: (header) => {
      if (hashes.fail) throw new Error('no hash now');
      hashes.n += 1;
      return devShareHash(header);
    },
  });
  return { ...made, hashes };
}
function cost(x, fn) {
  const before = x.hashes.n;
  const r = fn();
  return [r, x.hashes.n - before];
}
// A chain of `blocks` blocks on a node of its own, with its miner: what other nodes are given.
function source(blocks) {
  const s = devNode();
  s.miner = honestNodeMiner({ node: s.node, keys: walletKeys(), clock: s.clock });
  s.mined = [];
  for (let i = 0; i < blocks; i++) s.mined.push(s.miner.mine().block);
  return s;
}
function follow(x, s) {
  x.clock.ms = s.clock.ms;
  for (const block of s.mined) assert.equal(x.node.acceptBlock(block).ok, true);
}

test('a block that comes does not make a node hash the shares it holds again', () => {
  const s = source(3);
  const x = counting();
  follow(x, s);
  // Six shares, made elsewhere, into the node's pool: each is hashed once, when it comes.
  const timeMs = s.node.tip.timeMs + 60_000n;
  s.clock.ms = timeMs;
  x.clock.ms = timeMs;
  const made = s.node.candidate({ timeMs, seats: [] });
  const shares = Array.from({ length: 6 }, () => honestDagShare({ dag: s.node.dag, keys: walletKeys(), tier: 1, template: made.template, timeMs }));
  for (const share of shares) assert.deepEqual(cost(x, () => x.node.submitShare(share.wire).ok), [true, 1]);
  // A share it holds, offered again: no hash.
  assert.deepEqual(cost(x, () => x.node.submitShare(shares[0].wire).reason), ['share_known', 0]);
  // A block comes (it seats none of them): one hash, its own header's.
  const block = s.miner.mine().block;
  x.clock.ms = s.clock.ms;
  assert.deepEqual(cost(x, () => x.node.acceptBlock(block).ok), [true, 1]);
  assert.equal(x.node.shares.size, 6);
  // What the node would mine next seats them all: no hash.
  const next = cost(x, () => x.node.candidate({ timeMs: x.node.tip.timeMs + 90_000n }));
  assert.deepEqual([next[0].ok, next[0].template !== undefined, next[0].seats.length, next[1]], [true, true, 6, 0]);
  // The next block, which seats them (R163, SY-15 A), costs its own hash alone; the node keeps
  // them in its pool until a block commits them.
  const seating = s.miner.mine({ seats: shares }).block;
  assert.deepEqual([seating.seats.length, seating.shares.length], [6, 0]);
  x.clock.ms = s.clock.ms;
  assert.deepEqual(cost(x, () => x.node.acceptBlock(seating).ok), [true, 1]);
  assert.equal(x.node.shares.size, 6);
  // And the block after it, which commits them, costs its own hash alone as well.
  const committing = s.miner.mine().block;
  assert.deepEqual([committing.shares.length, committing.seats.length], [6, 0]);
  x.clock.ms = s.clock.ms;
  assert.deepEqual(cost(x, () => x.node.acceptBlock(committing).ok), [true, 1]);
  assert.equal(x.node.shares.size, 0);
});

test('a chain is hashed when its headers are checked, and not again when its blocks are applied', () => {
  const s = source(12);
  const headers = s.node.headers(1, 12);
  const fetch = (h) => s.node.serve(h);
  // Headers first, as a peer gives them, then the blocks: twelve hashes in all.
  const x = counting();
  x.clock.ms = s.clock.ms;
  const [checked, first] = cost(x, () => x.node.checkHeaders(headers, 0));
  assert.deepEqual([checked.ok, first], [true, 12]);
  assert.deepEqual(cost(x, () => x.node.syncChain(checked.run, fetch).ok), [true, 0]);
  assert.equal(x.node.height, 12);
  // The headers and the blocks in one call: twelve as well.
  const y = counting();
  y.clock.ms = s.clock.ms;
  assert.deepEqual(cost(y, () => y.node.syncChain(headers, fetch).ok), [true, 12]);
  // A block told by its header first: one hash for the header and the block.
  const block = s.miner.mine().block;
  x.clock.ms = s.clock.ms;
  assert.deepEqual(cost(x, () => x.node.checkHeader(block.header).ok), [true, 1]);
  assert.deepEqual(cost(x, () => x.node.acceptBlock(block).ok), [true, 0]);
});

test('the hashes a node keeps: so many, only whole ones, and none where a check is to cost what it costs a node that never saw the header', () => {
  const x = counting();
  const { dag } = x.node;
  const header = () => randomBytes(128);
  const first = header();
  const hash = dag.shareHash(first);
  assert.ok(hash.equals(devShareHash(first)));
  // Kept: asked again, it is not made again, and what is given is the caller's own copy.
  const [again, none] = cost(x, () => dag.shareHash(first));
  assert.deepEqual([again.equals(hash), none], [true, 0]);
  again.fill(0);
  assert.ok(dag.shareHash(first).equals(hash));
  // verifyAnew: made again, whatever is kept. (A stem copy of a held share is checked so.)
  assert.deepEqual(cost(x, () => x.node.verifyAnew(() => dag.shareHash(first)).equals(hash)), [true, 1]);
  assert.equal(cost(x, () => dag.shareHash(first))[1], 0);
  // A hash that could not be made is not kept: it is made when it can be.
  const second = header();
  x.hashes.fail = true;
  assert.throws(() => dag.shareHash(second), /no hash now/);
  assert.equal(cost(x, () => dag.shareHash(first))[1], 0);
  x.hashes.fail = false;
  assert.equal(cost(x, () => dag.shareHash(second))[1], 1);
  // No more than HASH_MEMO are kept, and the one asked for longest ago goes first.
  assert.equal(HASH_MEMO, 8192);
  assert.equal(cost(x, () => { for (let i = 0; i < HASH_MEMO - 2; i++) dag.shareHash(header()); })[1], HASH_MEMO - 2);
  assert.equal(cost(x, () => dag.shareHash(first))[1], 0);
  dag.shareHash(header());
  assert.deepEqual([cost(x, () => dag.shareHash(first))[1], cost(x, () => dag.shareHash(second))[1]], [0, 1]);
  // What the hash gives is the caller's, and is not what is kept.
  const mine = header();
  dag.shareHash(mine).fill(0);
  assert.ok(dag.shareHash(mine).equals(devShareHash(mine)));
  // The marks of the hash the node was given are on the one its checks use.
  assert.deepEqual([dag.shareHash[CLEAR_WITNESS], devNode().node.dag.shareHash[CLEAR_WITNESS]], [undefined, true]);
  // A hash that keeps hashes of its own marks the way past them: verifyAnew goes that way.
  const ways = { kept: 0, anew: 0 };
  const keeping = (bytes) => {
    ways.kept += 1;
    return devShareHash(bytes);
  };
  Object.defineProperty(keeping, HASH_ANEW, { value: (bytes) => {
    ways.anew += 1;
    return devShareHash(bytes);
  } });
  const k = devNode({ shareHash: keeping }).node;
  assert.ok(k.dag.shareHash(first).equals(hash) && k.verifyAnew(() => k.dag.shareHash(first)).equals(hash) && k.dag.shareHash(first).equals(hash));
  assert.deepEqual(ways, { kept: 1, anew: 1 });
});

// (What a check of something on the stem makes is not kept. The
// peers' side: qr_peer_stem_unkept.test.js.)
// A node that counts the hashes it makes and the claim proofs it verifies, on a hash that keeps
// what it made unless it is told not to, as the real one does; and a transaction it can check.
function unkeptScene() {
  const did = { hashes: 0, runs: 0 };
  const kept = new Set();
  const make = (header, keep) => {
    did.hashes += 1;
    if (keep) kept.add(header.toString('hex'));
    return devShareHash(header);
  };
  const shareHash = (header, keep = true) => (kept.has(header.toString('hex')) ? devShareHash(header) : make(header, keep));
  Object.defineProperty(shareHash, HASH_ANEW, { value: (header, keep = true) => make(header, keep) });
  const verifyClaim = (pub, proof) => {
    did.runs += 1;
    return referenceVerifyClaim(pub, proof);
  };
  const { node, clock } = devNode({ shareHash, verifiers: { verifyClaim } });
  const keys = walletKeys();
  const miner = honestNodeMiner({ node, keys, clock });
  while (miner.credits.length < 1) miner.mine();
  miner.settle();
  const { tx } = honestQClaim({ ledger: node.ledger, shares: miner.credits.splice(0, 1), addr: keys.address(0).addr, fee: 1n });
  // One check of the transaction and one hash of this header: [verifier runs, hashes made].
  const check = (header) => {
    const was = { ...did };
    assert.equal(node.mempool.checkOffered(tx).ok, true);
    assert.ok(node.dag.shareHash(header).equals(devShareHash(header)));
    return [did.runs - was.runs, did.hashes - was.hashes];
  };
  return { node, check, did };
}

test('a check whose results are not kept leaves no verdict and no hash behind; one that keeps them does, as before', () => {
  const { node, check } = unkeptScene();
  const header = randomBytes(128);
  for (let time = 1; time <= 2; time++) assert.deepEqual(node.verifyAnew(() => check(header), false), [1, 1], `anew, time ${time}`);
  for (let time = 1; time <= 2; time++) assert.deepEqual(node.unkept(() => check(header)), [1, 1], `unkept, time ${time}`);
  // Kept by a check made anew that keeps what it makes: the next needs neither.
  assert.deepEqual(node.verifyAnew(() => check(header)), [1, 1]);
  assert.deepEqual(check(header), [0, 0]);
  // What is kept is used by an unkept check, not by one made anew; and neither takes it away.
  assert.deepEqual(node.unkept(() => check(header)), [0, 0]);
  assert.deepEqual(node.verifyAnew(() => check(header), false), [1, 1]);
  assert.deepEqual(check(header), [0, 0]);
});

test('what is taken into the open inside a check that keeps nothing is kept, and the check keeps nothing again after it', () => {
  for (const around of ['anew', 'unkept']) {
    const { node, check } = unkeptScene();
    const inside = (fn) => (around === 'anew' ? node.verifyAnew(fn, false) : node.unkept(fn));
    const [first, second] = [randomBytes(128), randomBytes(128)];
    inside(() => {
      assert.deepEqual(node.keeping(() => check(first)), [1, 1], around);
      assert.ok(node.dag.shareHash(second).equals(devShareHash(second)));
    });
    // The verdict and the first hash are kept; the second hash, made after, is not.
    assert.deepEqual([check(first), check(second)], [[0, 0], [0, 1]], around);
  }
});

test('a check that throws leaves the node keeping, or not keeping, what it did before it', () => {
  const stop = () => { throw new Error('stop'); };
  const ways = { anew: (n) => n.verifyAnew(stop, false), unkept: (n) => n.unkept(stop), keeping: (n) => n.keeping(stop) };
  for (const [way, run] of Object.entries(ways)) {
    const { node, check } = unkeptScene();
    const header = randomBytes(128);
    assert.throws(() => run(node), /stop/);
    assert.deepEqual([check(header), check(header)], [[1, 1], [0, 0]], way);
  }
  // One that keeps, inside one that does not.
  const { node, check } = unkeptScene();
  const header = randomBytes(128);
  node.unkept(() => {
    assert.throws(() => node.keeping(stop), /stop/);
    assert.deepEqual(check(header), [1, 1]);
  });
  assert.deepEqual(check(header), [1, 1]);
});

// How many hashes the node makes when it is asked for this header's.
function hashesOf({ node, did }, header) {
  const was = did.hashes;
  assert.ok(node.dag.shareHash(header).equals(devShareHash(header)));
  return did.hashes - was;
}

test('inside one check that keeps nothing a header is hashed once, also by a check inside it; after it the header is hashed again', () => {
  const s = unkeptScene();
  const { node } = s;
  const [first, second] = [randomBytes(128), randomBytes(128)];
  for (let time = 1; time <= 2; time++) {
    node.unkept(() => {
      assert.deepEqual([hashesOf(s, first), hashesOf(s, first)], [1, 0], `time ${time}`);
      // What is given is the caller's own copy.
      node.dag.shareHash(first).fill(0);
      assert.equal(hashesOf(s, first), 0);
      // A check inside it reads what was made before it, and what it makes serves the rest.
      node.unkept(() => assert.deepEqual([hashesOf(s, first), hashesOf(s, second)], [0, 1]));
      assert.deepEqual([hashesOf(s, first), hashesOf(s, second)], [0, 0]);
    });
  }
  // Nothing of either is left: each is made again, and kept from then on.
  assert.deepEqual([hashesOf(s, first), hashesOf(s, second)], [1, 1]);
  assert.deepEqual([hashesOf(s, first), hashesOf(s, second)], [0, 0]);
});

test('a check made anew inside one that keeps nothing hashes the header itself, whatever was hashed before it there', () => {
  const s = unkeptScene();
  const { node } = s;
  const header = randomBytes(128);
  node.unkept(() => {
    assert.equal(hashesOf(s, header), 1);
    for (let time = 1; time <= 2; time++) assert.equal(node.verifyAnew(() => hashesOf(s, header), false), 1, `anew, time ${time}`);
  });
  assert.equal(hashesOf(s, header), 1);
});

test('a check that keeps nothing and throws leaves no hash behind; one that throws inside another leaves that one what it had', () => {
  const s = unkeptScene();
  const { node } = s;
  const header = randomBytes(128);
  const thrown = () => node.unkept(() => {
    hashesOf(s, header);
    throw new Error('stop');
  });
  assert.throws(thrown, /stop/);
  node.unkept(() => {
    assert.equal(hashesOf(s, header), 1);
    assert.throws(thrown, /stop/);
    assert.equal(hashesOf(s, header), 0);
  });
  assert.equal(hashesOf(s, header), 1);
});

test('a hash made inside a check that keeps nothing is the caller\'s own copy, the first one too: what the caller does with it is not in the next', () => {
  const s = unkeptScene();
  const { node } = s;
  const header = randomBytes(128);
  node.unkept(() => {
    node.dag.shareHash(header).fill(0);
    assert.equal(hashesOf(s, header), 0);
  });
});

test('a check made anew that keeps what it makes keeps nothing inside a check that keeps nothing', () => {
  const { node, check } = unkeptScene();
  const header = randomBytes(128);
  assert.deepEqual(node.unkept(() => node.verifyAnew(() => check(header), true)), [1, 1]);
  assert.deepEqual(check(header), [1, 1]);
  assert.deepEqual(check(header), [0, 0]);
});

// (shearHashPow(header, kept, timed) and its way made anew (header, kept), pow.js: a miner's search
// asks for neither. The way made anew makes the cover, once a minute; the timed one never does.)
test('a node hashes what it checks and keeps nothing of the way a stem passed on is hashed, the cover made when one is due; the judging of a block, kept or on trial, asks for the timed hash and makes no cover', () => {
  const asked = [];
  const covers = { due: false, made: 0 };
  const shareHash = (header, ...how) => {
    asked.push(['plain', ...how]);
    return devShareHash(header);
  };
  Object.defineProperty(shareHash, HASH_ANEW, { value: (header, ...how) => {
    asked.push(['anew', ...how]);
    if (covers.due) covers.made += 1;
    covers.due = false;
    return devShareHash(header);
  } });
  const { node } = devNode({ shareHash });
  const hash = () => node.dag.shareHash(randomBytes(128));
  // [how the hash was asked for, covers made], with a cover due.
  const how = (run) => {
    asked.length = 0;
    Object.assign(covers, { due: true, made: 0 });
    run();
    return [[...asked], covers.made];
  };
  const stem = how(() => node.verifyAnew(hash, false));
  assert.deepEqual(stem, [[['anew', false]], 1], 'a stem passed on');
  assert.deepEqual(how(() => node.unkept(hash)), stem, 'a check of the node\'s own that keeps nothing');
  // One minute, one cover, whichever of the two comes first.
  assert.deepEqual(how(() => {
    node.unkept(hash);
    node.verifyAnew(hash, false);
  }), [[['anew', false], ['anew', false]], 1]);
  assert.deepEqual(how(hash), [[['plain', true, true]], 0], 'kept');
  assert.deepEqual(how(() => node.keeping(hash)), [[['plain', false, true]], 0], 'on trial');
  assert.deepEqual(how(() => node.unkept(() => node.keeping(hash))), [[['plain', false, true]], 0], 'on trial, inside a check that keeps nothing');
  const { header } = honestNodeBlock({ node, keys: walletKeys(), tier: 1, timeMs: node.tip.timeMs + 1n }).block;
  const [checks, made] = how(() => node.checkHeader(header));
  assert.equal(made, 0);
  assert.ok(checks.every(([way, , timed]) => way === 'plain' && timed === true));
});
