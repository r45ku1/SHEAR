// The proof of work of the quantum-resistant chain (owner ruling C-845, Phase 2): ShearHash-v3
// over the 128-byte header, for blocks and for shares, and the rule that every network but the
// developer network takes ShearHash and the Binius64 verifiers and nothing else.
// Needs the ShearHash addon (crypto/native/shearhash.node); a run without it fails.
import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { rmSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { H } from './qr/suite.js';
import * as shear from './shear_hash.js';
import * as ledgerRules from './qr/ledger.js';
import { QNode } from './qr/node.js';
import { ShareDag, blockWork, tierWork, meetsWork } from './qr/share_dag.js';
import { bitsRuleOf, ASERT_HALFLIFE_MS, MIN_BITS } from './qr/difficulty.js';
import { encodeHeader, decodeHeader, QHEADER_VERSION } from './qr/block.js';
import { bookId, QR_NETWORKS, QR_REGTEST, QR_REGTEST_BOOK as BOOK } from './qr/params.js';
import { RESERVE_REGTEST as NET } from './qr/reserve.js';
import { biniusVerifiers } from './qr/binius.js';
import { PEER, PEER_MSG as T, peerSay } from './qr/peer.js';
import { shareFloorTier } from './qr/share_dag.js';
import { newClock, closePeers, peerNode, rogue, settled, pause } from './qr_dev/peer_kit.js';
import {
  walletKeys, devNode, honestNodeMiner, honestDagShare, attackDagShare, attackNodeBlock,
  referenceVerifySpend, referenceVerifyLock, referenceVerifyBatch, referenceVerifyClaim, referenceVerifyReserve, referenceProofBytes, referenceProofWire, devShareHash,
} from './qr/dev_kit.js';


// The clock of these tests' hand-built DAGs: later than every header they make.
const now = () => 1n << 60n;
const { QLedger } = ledgerRules;
const { shearHash, shearKey, setHashBackend, hashBackendKind, hashBackendName, hashKeyBuilds } = shear;
const here = dirname(fileURLToPath(import.meta.url));
const WORK = join(process.env.QUILL_WORK_DIR ?? here, `.qr-pow-unit-${process.pid}`);
test.after(() => rmSync(WORK, { recursive: true, force: true }));
test.after(closePeers);
const pow = await import('./qr/pow.js').catch(() => ({}));
// The light JIT gives the same digest as the interpreter, faster.
setHashBackend('jit');

const header = (o = {}) => encodeHeader({ version: QHEADER_VERSION, prev: Buffer.alloc(48, 1), bodyRoot: Buffer.alloc(48, 2), timeMs: 1_800_000_000_000n, bits: 0x60000, nonce: 1n, ...o });

test('the proof of work is ShearHash-v3 of the 128-byte header: a known answer, and a key from the parent, the body root and the target', () => {
  assert.equal(hashBackendKind(), 'native', 'the ShearHash addon is built');
  assert.equal(typeof pow.shearHashPow, 'function');
  const h = header();
  assert.equal(h.length, 128);
  assert.equal(pow.shearHashPow(h).toString('hex'), '7fc2dc60f43c82a40391de258ffcbf52f860a8007d89178436cd4284f7099e20');
  assert.deepEqual(pow.shearHashPow(h), shearHash(h));
  assert.throws(() => pow.shearHashPow(h.subarray(1)), /qr_header_len/);
  assert.throws(() => pow.shearHashPow(h.toString('hex')), /qr_header_len/);
  // The RandomX key is the block's own: its parent, its body root (so its coinbase and its
  // share commitment) and its target. The time and the nonce are not in it, so a search keeps
  // one key.
  const key = shearKey(h);
  assert.deepEqual(shearKey(header({ nonce: 99n })), key);
  assert.deepEqual(shearKey(header({ timeMs: 1_800_000_090_000n })), key);
  assert.notDeepEqual(shearKey(header({ prev: Buffer.alloc(48, 3) })), key);
  assert.notDeepEqual(shearKey(header({ bodyRoot: Buffer.alloc(48, 3) })), key);
  // Every byte of the two 48-byte fields is in the key, the last one too.
  const lastOfPrev = Buffer.alloc(48, 1);
  lastOfPrev[47] ^= 1;
  const lastOfRoot = Buffer.alloc(48, 2);
  lastOfRoot[47] ^= 1;
  assert.notDeepEqual(shearKey(header({ prev: lastOfPrev })), key);
  assert.notDeepEqual(shearKey(header({ bodyRoot: lastOfRoot })), key);
  assert.notDeepEqual(shearKey(header({ bits: 0x60001 })), key);
  // The hash covers the whole header.
  assert.notDeepEqual(pow.shearHashPow(header({ nonce: 2n })), pow.shearHashPow(h));
  assert.notDeepEqual(pow.shearHashPow(header({ timeMs: 1_800_000_000_001n })), pow.shearHashPow(h));
});

test('every network but regtest takes ShearHash and the Binius64 verifiers, and nothing else', () => {
  const network = bookId(QR_NETWORKS.testnet.name, H('emptyLeaf'));
  const genesis = { id: H('emptyLeaf'), bits: 17 * 65536, timeMs: 1_800_000_000_000n };
  const bitsRule = bitsRuleOf(genesis);
  // A stand-in that carries no test mark: any other hash function.
  const plain = (h) => createHash('sha256').update(h).digest();
  const dagOn = (book, shareHash) => new ShareDag({ book, genesis, shareHash, bitsRule, now });
  assert.throws(() => dagOn(network, plain), /qr_dag_real_pow/);
  assert.throws(() => dagOn(network, (h) => pow.shearHashPow(h)), /qr_dag_real_pow/, 'a wrapper is not ShearHash');
  assert.throws(() => dagOn(network, devShareHash), /qr_dag_dev_hash/);
  // The mark is not a registered symbol: no other code can make one of the same name.
  const forged = (h) => plain(h);
  for (const name of ['shear.qr.real-pow', 'shear.qr.real-verifier']) Object.defineProperty(forged, Symbol.for(name), { value: true });
  assert.throws(() => dagOn(network, forged), /qr_dag_real_pow/);
  assert.equal(dagOn(network, pow.shearHashPow).book.equals(network), true);
  // The developer network takes any of them.
  for (const f of [plain, devShareHash, pow.shearHashPow]) assert.equal(dagOn(BOOK, f).book.equals(BOOK), true);

  const real = biniusVerifiers({ bin: 'no-binary-is-run-here', workDir: join(WORK, 'run') });
  const all = { ...real.verifiers, proofBytes: real.proofBytes };
  assert.deepEqual(Object.keys(all).sort(), ['proofBytes', 'verifyBatch', 'verifyClaim', 'verifyLock', 'verifyReserve', 'verifySpend']);
  assert.equal(new QLedger({ ...all, book: network, reserve: NET }).book.equals(network), true);
  for (const name of Object.keys(all)) {
    // Every one of them is the real one: none missing, none wrapped, none of another make.
    const wrapped = (...args) => all[name](...args);
    assert.throws(() => new QLedger({ ...all, [name]: wrapped, book: network, reserve: NET }), /qr_ledger_real_verifier/, `${name} wrapped`);
    assert.throws(() => new QLedger({ ...all, [name]: Object.assign((...a) => all[name](...a), forged), book: network, reserve: NET }), /qr_ledger_real_verifier/);
    const { [name]: _, ...without } = all;
    assert.throws(() => new QLedger({ ...without, book: network, reserve: NET }), /qr_ledger_real_verifier|qr_ledger_verifier/, `${name} missing`);
  }
  const reference = { verifySpend: referenceVerifySpend, verifyLock: referenceVerifyLock, verifyBatch: referenceVerifyBatch, verifyClaim: referenceVerifyClaim, verifyReserve: referenceVerifyReserve };
  assert.throws(() => new QLedger({ ...reference, proofBytes: referenceProofBytes, book: network, reserve: NET }), /qr_ledger_clear_witness/);
  // On regtest the ledger takes the real ones, the reference ones, or a test's own.
  assert.equal(new QLedger({ ...all, book: BOOK, reserve: NET }).height, 0);
  assert.equal(new QLedger({ verifySpend: () => ({ ok: true }), book: BOOK, reserve: NET }).height, 0);

  // A node is held to both.
  const nodeOn = (book, more) => new QNode({ book, genesis, reserve: NET, verifiers: real.verifiers, proofBytes: real.proofBytes, proofWire: real.proofWire, shareHash: pow.shearHashPow, minPrunedWork: 1n, ...more });
  assert.equal(nodeOn(network).height, 0);
  // And it is told the work a chain must show before a body may come without its proofs
  // (C-847 item 2): a network's node cannot go without that figure, the developer network's can.
  assert.throws(() => nodeOn(network, { minPrunedWork: undefined }), /qr_node_pruned_work/);
  assert.throws(() => nodeOn(network, { minPrunedWork: 0n }), /qr_node_pruned_work/);
  assert.throws(() => nodeOn(network, { minPrunedWork: 1 }), /qr_node/);
  assert.equal(nodeOn(BOOK, { minPrunedWork: undefined }).minPrunedWork, 0n);
  assert.throws(() => nodeOn(network, { shareHash: plain }), /qr_dag_real_pow/);
  assert.throws(() => nodeOn(network, { verifiers: { ...real.verifiers, verifyClaim: (...a) => real.verifiers.verifyClaim(...a) } }), /qr_ledger_real_verifier/);
  assert.throws(() => nodeOn(network, { proofBytes: (p) => p.length }), /qr_ledger_real_verifier/);
  assert.throws(() => nodeOn(network, { verifiers: reference }), /qr_ledger_clear_witness/);
});

test('a node of a network takes no way to check proofs ahead but the Binius64 verifier\'s own', () => {
  const network = bookId(QR_NETWORKS.testnet.name, H('emptyLeaf'));
  const genesis = { id: H('emptyLeaf'), bits: 17 * 65536, timeMs: 1_800_000_000_000n };
  const real = biniusVerifiers({ bin: 'no-binary-is-run-here', workDir: join(WORK, 'ahead') });
  const nodeOn = (book, proofsAhead) => new QNode({ book, genesis, reserve: NET, verifiers: real.verifiers, proofBytes: real.proofBytes, proofWire: real.proofWire, shareHash: pow.shearHashPow, minPrunedWork: 1n, proofsAhead });
  // One that vouches for every proof, the same with a mark of the same name, and the real one
  // behind a wrapper.
  const vouch = async (items) => items.length;
  const forged = async (items) => items.length;
  Object.defineProperty(forged, Symbol.for('shear.qr.real-verifier'), { value: true });
  for (const not of [vouch, forged, (items) => real.ahead(items)]) {
    assert.throws(() => nodeOn(network, not), /^Error: qr_node_verifier$/);
    assert.equal(nodeOn(BOOK, not).checksAhead, true, 'the developer network takes any');
  }
  assert.equal(nodeOn(network, real.ahead).checksAhead, true);
  assert.equal(nodeOn(network, null).checksAhead, false);
});

test('a regtest node on real ShearHash: blocks, and the shares they seat and then commit, meet their targets on the ShearHash of their own headers', () => {
  const clock = { ms: 1_800_000_000_000n };
  const node = new QNode({
    book: BOOK,
    genesis: { id: QR_REGTEST.genesisId, bits: QR_REGTEST.genesisBits, timeMs: clock.ms },
    reserve: NET,
    verifiers: { verifySpend: referenceVerifySpend, verifyLock: referenceVerifyLock, verifyBatch: referenceVerifyBatch, verifyClaim: referenceVerifyClaim, verifyReserve: referenceVerifyReserve },
    proofBytes: referenceProofBytes,
    proofWire: referenceProofWire,
    shareHash: pow.shearHashPow,
    now: () => clock.ms,
  });
  const alice = walletKeys();
  const bob = walletKeys();
  const miner = honestNodeMiner({ node, keys: alice, clock });
  // The first block comes four hours late, so the target falls two bits to the lowest, 4 bits.
  miner.mine({ timeMs: clock.ms + 2n * ASERT_HALFLIFE_MS + 90_000n });
  const holds = (made) => {
    const h = decodeHeader(made.block.header);
    assert.ok(meetsWork(shearHash(made.block.header), blockWork(h.bits)), 'the block meets its target on ShearHash');
    assert.ok(meetsWork(shearHash(made.block.header), tierWork(made.block.coinbase.tier)));
    for (const s of made.block.shares) assert.ok(meetsWork(shearHash(s.header), tierWork(s.coinbase.tier)), 'a share meets its tier on ShearHash');
    return h;
  };
  let shares = 0;
  // A block seats the shares given to it and the block after it commits them (R163, SY-15 A):
  // none, one, two and three are seated, and a last block commits the three.
  const seated = [0, 1, 2, 3, 0];
  for (const [i, n] of seated.entries()) {
    const template = node.candidate({ timeMs: node.tip.timeMs + 90_000n }).template;
    const riding = [0, 1, 2].slice(0, n).map((tier) => honestDagShare({ dag: node.dag, keys: bob, tier, template }));
    const made = miner.mine({ seats: riding });
    assert.equal(holds(made).bits, MIN_BITS);
    assert.equal(made.block.shares.length, i === 0 ? 0 : seated[i - 1], 'a block commits what its parent seated');
    shares += made.block.shares.length;
    // Each share's key is its own: its commitment is under its body root.
    const keys = new Set([made.block, ...made.block.shares].map((s) => shearKey(s.header).toString('hex')));
    assert.equal(keys.size, 1 + made.block.shares.length);
  }
  assert.equal(shares, 6);
  assert.equal(node.height, 6);

  // A header that misses its target on ShearHash is refused, as a share and as a block.
  clock.ms = node.tip.timeMs + 90_000n;
  const template = node.candidate({ timeMs: node.tip.timeMs + 90_000n }).template;
  const low = attackDagShare({ dag: node.dag, keys: bob, tier: 3, template }, 'work', 'unmet');
  assert.equal(meetsWork(shearHash(low.wire.header), tierWork(3)), false);
  const r = node.candidate({ timeMs: node.tip.timeMs + 90_000n, seats: [low.wire] });
  assert.deepEqual([r.reason, r.index], ['seat:share_work', 0]);
  const weak = attackNodeBlock({ node, keys: alice, tier: 2 }, 'work', 'unmet');
  assert.equal(node.acceptBlock(weak.block).reason, 'block_work');
  assert.equal(node.height, 6);
});

test('a header hashed once is not hashed again', () => {
  // There is no hash but the addon's: shear_hash.js runs no miner program.
  assert.equal(shear.hashViaMiner, undefined);
  assert.equal(shear.minerBin, undefined);

  // The same header gives the same hash without the work being done twice: a share is
  // checked when a template is made and again in its block, a header in a sync is checked
  // alone and again with its body. A failed hash is not kept.
  const h1 = header({ nonce: 0x51n });
  const h2 = header({ nonce: 0x52n });
  const before = pow.powStats();
  const first = pow.shearHashPow(h1);
  assert.deepEqual(pow.powStats(), { ...before, hashed: before.hashed + 1, kept: before.kept + 1 });
  const again = pow.shearHashPow(Buffer.from(h1));
  assert.deepEqual(again, first);
  assert.deepEqual(again, shearHash(h1));
  assert.deepEqual(pow.powStats(), { ...before, hashed: before.hashed + 1, reused: before.reused + 1, kept: before.kept + 1 });
  // What comes back is the caller's own copy.
  again.fill(0);
  assert.deepEqual(pow.shearHashPow(h1), first);
  assert.notDeepEqual(pow.shearHashPow(h2), first);
  assert.equal(pow.powStats().hashed, before.hashed + 2);
  assert.ok(pow.POW_MEMO >= 1_024 && pow.powStats().kept <= pow.POW_MEMO);
  assert.throws(() => pow.shearHashPow(h1.subarray(1)), /qr_header_len/);
  // Where a check is to cost what it costs a node that never saw the header, the hash is
  // made again whatever is kept: the way to that is marked on the hash (HASH_ANEW), and a
  // node goes that way inside verifyAnew.
  const anew = pow.shearHashPow[ledgerRules.HASH_ANEW];
  assert.equal(typeof anew, 'function');
  // (What that costs, with the addon and without, is in the tests below.)
  const mid = pow.powStats();
  assert.deepEqual(anew(h1), first);
  assert.equal(pow.powStats().hashed, mid.hashed + 1);
  assert.throws(() => anew(h1.subarray(1)), /qr_header_len/);
  const { node } = devNode({ shareHash: pow.shearHashPow });
  const seen = pow.powStats();
  assert.deepEqual(node.dag.shareHash(h1), first);
  assert.deepEqual([pow.powStats().hashed, pow.powStats().covered], [seen.hashed, seen.covered]);
  assert.deepEqual(node.verifyAnew(() => node.dag.shareHash(h1)), first);
  assert.deepEqual([pow.powStats().hashed, pow.powStats().covered], [seen.hashed + 1, seen.covered]);
});

// The hash as a node's check asks for it (crypto/qr/node.js): timed, and kept unless it says not.
const timedHash = (h, kept = true) => pow.shearHashPow(h, kept, true);
// How long a call takes, in ms.
const timed = (f) => {
  const from = process.hrtime.bigint();
  f();
  return Number(process.hrtime.bigint() - from) / 1e6;
};

test('with the ShearHash addon loaded: a hash made anew costs one key set-up, no more and no less, whether the header was hashed before, is new, or has the key used last, and it leaves the header\'s own key in place (C-885, C-897 item 1)', () => {
  // ShearHash keeps the RandomX key it used last, and a header of that key is hashed without
  // the set-up, which is most of a hash's cost; and the hashes made are kept. A stem copy
  // of a share a node holds would be answered that much sooner than by a node that never
  // saw it, and the time would tell which nodes hold it (C-854 item 3). A node that never
  // saw a share pays one key set-up and one hash for it: every share has its own key. So
  // that is what the hash made anew costs, whatever came before, and the header is
  // hashed itself each time, so that the key in place after it is the header's own, as at
  // a node that never saw it:
  // - a header whose key is not the one in place is hashed, its key set up;
  // - a header whose key is in place is hashed, and the time of the set-up it did not
  //   need is waited out.
  // (C-897 item 1. Before, a header whose hash was kept was not hashed: a header of a key
  // drawn there was, the cover, and that key was left in place. The next header of the
  // share's key then cost a set-up at a node that held the share and none at one that
  // did not.)
  assert.equal(hashBackendKind(), 'native');
  const anew = pow.shearHashPow[ledgerRules.HASH_ANEW];
  const h = header({ nonce: 0x61n, bodyRoot: Buffer.alloc(48, 0x61) });
  const digest = pow.shearHashPow(h);
  // (The time of a set-up on this backend is taken before the first hash made anew.)
  anew(h);
  // With the key in place (the header was hashed last): the quickest of three.
  const warm = Math.min(timed(() => shearHash(h)), timed(() => shearHash(h)), timed(() => shearHash(h)));
  // With a key that is new: the quickest of three.
  const cold = Math.min(...[0x70n, 0x71n, 0x72n].map((n) => timed(() => shearHash(header({ nonce: n, bodyRoot: Buffer.alloc(48, Number(n)) })))));
  assert.ok(cold > 2.5 * warm, `a new key ${cold.toFixed(1)} ms, the key in place ${warm.toFixed(1)} ms`);
  const like = (ms, what) => assert.ok(ms > 0.7 * cold && ms < 1.6 * cold, `${what}: ${ms.toFixed(1)} ms, a new key ${cold.toFixed(1)} ms`);
  const elsewhere = () => shearHash(header({ nonce: 0x7fn, bodyRoot: Buffer.alloc(48, 0x7f) }));
  // Kept, and its key the one in place: hashed, and the set-up waited out.
  shearHash(h);
  let before = pow.powStats();
  let builds = hashKeyBuilds();
  let got = null;
  like(timed(() => { got = anew(h); }), 'kept, its key in place');
  assert.deepEqual(got, digest);
  assert.deepEqual([pow.powStats(), hashKeyBuilds()], [{ ...before, hashed: before.hashed + 1, waited: before.waited + 1 }, builds]);
  // Kept, and another key in place: hashed, its key set up.
  elsewhere();
  before = pow.powStats();
  builds = hashKeyBuilds();
  like(timed(() => { got = anew(h); }), 'kept, another key in place');
  assert.deepEqual(got, digest);
  assert.deepEqual([pow.powStats(), hashKeyBuilds()], [{ ...before, hashed: before.hashed + 1 }, builds + 1]);
  // What is given is the caller's own copy.
  got.fill(0);
  assert.deepEqual(anew(h), digest);
  // New: hashed once, its own key set up, and kept from then on.
  const fresh = header({ nonce: 0x63n, bodyRoot: Buffer.alloc(48, 0x63) });
  before = pow.powStats();
  builds = hashKeyBuilds();
  like(timed(() => { got = anew(fresh); }), 'new');
  assert.deepEqual(got, shearHash(fresh));
  assert.deepEqual([pow.powStats(), hashKeyBuilds()], [{ ...before, hashed: before.hashed + 1, kept: before.kept + 1 }, builds + 1]);
  like(timed(() => anew(fresh)), 'kept since');
  // New, with the key in place: another nonce of the search hashed last. Hashed plainly
  // it takes no set-up; made anew it takes the time of one all the same.
  const one = header({ nonce: 0x64n, bodyRoot: Buffer.alloc(48, 0x64) });
  const other = header({ nonce: 0x65n, bodyRoot: Buffer.alloc(48, 0x64) });
  shearHash(one);
  before = pow.powStats();
  builds = hashKeyBuilds();
  like(timed(() => { got = anew(other); }), 'new, its key in place');
  assert.deepEqual(got, shearHash(other));
  assert.deepEqual([pow.powStats(), hashKeyBuilds()], [{ ...before, hashed: before.hashed + 1, waited: before.waited + 1, kept: before.kept + 1 }, builds]);
  // The header that follows on the same key (another nonce of the share's search) costs
  // the same at a node that held the share and at one that did not: no set-up at either.
  // A node that holds it: the hash kept, and another key in place since.
  const held = header({ nonce: 0x90n, bodyRoot: Buffer.alloc(48, 0x90) });
  pow.shearHashPow(held);
  elsewhere();
  anew(held);
  builds = hashKeyBuilds();
  const after = timed(() => shearHash(header({ nonce: 0x91n, bodyRoot: Buffer.alloc(48, 0x90) })));
  assert.equal(hashKeyBuilds(), builds, 'a set-up for the header that follows, at a node that held the share');
  // A node that does not.
  const unseen = header({ nonce: 0x92n, bodyRoot: Buffer.alloc(48, 0x92) });
  elsewhere();
  anew(unseen);
  builds = hashKeyBuilds();
  const afterNew = timed(() => shearHash(header({ nonce: 0x93n, bodyRoot: Buffer.alloc(48, 0x92) })));
  assert.equal(hashKeyBuilds(), builds);
  assert.ok(after < 0.5 * cold && afterNew < 0.5 * cold, `${after.toFixed(1)} and ${afterNew.toFixed(1)} ms, a new key ${cold.toFixed(1)} ms`);
  // A header of a wrong length is refused before anything is hashed.
  assert.throws(() => anew(h.subarray(1)), /qr_header_len/);
  assert.equal(hashKeyBuilds(), builds);
  // On another backend a set-up takes another time, and none was timed there yet: two
  // headers of keys drawn here are hashed first, once, to time it (the first of them is
  // the first hash on that backend, and is not counted).
  const was = hashBackendName();
  try {
    setHashBackend(was === 'jit' ? 'interpreter' : 'jit');
    assert.notEqual(hashBackendName(), was);
    const a = header({ nonce: 0x67n, bodyRoot: Buffer.alloc(48, 0x67) });
    const b = header({ nonce: 0x68n, bodyRoot: Buffer.alloc(48, 0x67) });
    const c = header({ nonce: 0x69n, bodyRoot: Buffer.alloc(48, 0x67) });
    shearHash(a);
    before = pow.powStats();
    builds = hashKeyBuilds();
    assert.deepEqual(anew(b), shearHash(b));
    assert.deepEqual([pow.powStats(), hashKeyBuilds()], [{ ...before, hashed: before.hashed + 1, covered: before.covered + 2, kept: before.kept + 1 }, builds + 3]);
    // And not again: the next with its key in place waits the set-up out.
    assert.deepEqual(anew(c), shearHash(c));
    assert.deepEqual([pow.powStats(), hashKeyBuilds()], [{ ...before, hashed: before.hashed + 2, covered: before.covered + 2, waited: before.waited + 1, kept: before.kept + 2 }, builds + 3]);
  } finally {
    setHashBackend(was);
  }
  before = pow.powStats();
  builds = hashKeyBuilds();
  // The plain way times nothing: on a backend with no set-up timed since, the header's key is set
  // up once, and no other. A node's check asks for the timed hash, which is made as one made anew:
  // the two covers first, and then each new header's key is set up once.
  pow.shearHashPow(header({ nonce: 0x66n, bodyRoot: Buffer.alloc(48, 0x66) }));
  assert.deepEqual([pow.powStats(), hashKeyBuilds()], [{ ...before, hashed: before.hashed + 1, kept: before.kept + 1 }, builds + 1]);
  before = pow.powStats();
  builds = hashKeyBuilds();
  pow.shearHashPow(header({ nonce: 0x6an, bodyRoot: Buffer.alloc(48, 0x6a) }), true, true);
  assert.deepEqual([pow.powStats(), hashKeyBuilds()], [{ ...before, hashed: before.hashed + 1, covered: before.covered + 2, kept: before.kept + 1 }, builds + 3]);
  pow.shearHashPow(header({ nonce: 0x6bn, bodyRoot: Buffer.alloc(48, 0x6b) }), true, true);
  assert.deepEqual([pow.powStats(), hashKeyBuilds()], [{ ...before, hashed: before.hashed + 2, covered: before.covered + 2, kept: before.kept + 2 }, builds + 4]);
});

test('with the ShearHash addon loaded: a header hashed with nothing to be kept leaves nothing kept, made anew, timed or the plain way, with work of a sync beside the thread and without: asked for next, it is made again', () => {
  assert.equal(hashBackendKind(), 'native');
  const anew = pow.shearHashPow[ledgerRules.HASH_ANEW];
  let root = 0xd0;
  for (const beside of [false, true]) {
    for (const [what, hash] of [['anew', anew], ['timed', timedHash], ['the plain way', pow.shearHashPow]]) {
      const work = {};
      if (beside) ledgerRules.BESIDE.add(work);
      try {
        const h = header({ bodyRoot: Buffer.alloc(48, root++) });
        const say = `${what}, ${beside ? 'work beside the thread' : 'alone'}`;
        const before = pow.powStats();
        for (let time = 1; time <= 2; time++) {
          assert.deepEqual(hash(h, false), shearHash(h), say);
          const stats = pow.powStats();
          assert.deepEqual([stats.hashed - before.hashed, stats.reused - before.reused, stats.kept - before.kept], [time, 0, 0], `${say}, time ${time}`);
        }
        // (The control: hashed to be kept, it is.)
        pow.shearHashPow(h);
        pow.shearHashPow(h);
        const stats = pow.powStats();
        assert.deepEqual([stats.hashed - before.hashed, stats.reused - before.reused, stats.kept - before.kept], [3, 1, 1], say);
      } finally {
        ledgerRules.BESIDE.delete(work);
      }
    }
  }
});

test('with the ShearHash addon loaded: a header whose key is in place, for it was hashed last with nothing kept, takes a node\'s check as long as a header never seen', () => {
  assert.equal(hashBackendKind(), 'native');
  const anew = pow.shearHashPow[ledgerRules.HASH_ANEW];
  const clock = pow.powClock.now;
  const was = hashBackendName();
  // The test's clock: one ms for each look at it, and more when the test says so.
  let t = 0;
  let add = [];
  let root = 0xe0;
  // The hash of this header for a check, its hashing made to take so long: [how long it took,
  // set-ups waited out, keys set up].
  const checked = (h, ms) => {
    add = [0, 0, ms - 1];
    const [from, waited, builds] = [t, pow.powStats().waited, hashKeyBuilds()];
    timedHash(h);
    return [t - from, pow.powStats().waited - waited, hashKeyBuilds() - builds];
  };
  try {
    // (Another backend, with no set-up timed on it: set-ups of 200 ms, the two that time it and the
    // header's own.)
    anew(header({ bodyRoot: Buffer.alloc(48, root++) }));
    setHashBackend(was === 'jit' ? 'interpreter' : 'jit');
    pow.powClock.now = () => {
      t += 1 + (add.shift() ?? 0);
      return t;
    };
    add = [0, 0, 199, 0, 199, 0, 199];
    anew(header({ bodyRoot: Buffer.alloc(48, root++) }));
    const [stranger, ...never] = checked(header({ bodyRoot: Buffer.alloc(48, root++) }), 200);
    assert.deepEqual(never, [0, 1], 'never seen: its key is set up');
    assert.ok(Math.abs(stranger - 200) <= 6, `${stranger} ms`);
    for (const [what, hash] of [['made anew', anew], ['timed', timedHash], ['the plain way', pow.shearHashPow]]) {
      const h = header({ bodyRoot: Buffer.alloc(48, root++) });
      add = [0, 0, 199];
      hash(h, false);
      // (With its key in place the hash itself takes 20 ms.)
      const [took, ...did] = checked(h, 20);
      assert.deepEqual(did, [1, 0], `${what}: the set-up it did not need is waited out`);
      assert.ok(Math.abs(took - stranger) <= 6, `${what}: ${took} ms, a header never seen ${stranger} ms`);
    }
  } finally {
    pow.powClock.now = clock;
    setHashBackend(was);
  }
});

test('with the ShearHash addon loaded: the plain hash waits for nothing and hashes no cover, though its key is in place, a cover is due and work of a sync runs beside the thread', () => {
  assert.equal(hashBackendKind(), 'native');
  const anew = pow.shearHashPow[ledgerRules.HASH_ANEW];
  const clock = pow.powClock.now;
  const was = hashBackendName();
  let t = 0;
  let looks = 0;
  try {
    anew(header({ bodyRoot: Buffer.alloc(48, 0xb0) }));
    setHashBackend(was === 'jit' ? 'interpreter' : 'jit');
    pow.powClock.now = () => {
      looks += 1;
      t += 1;
      return t;
    };
    for (const [i, what] of ['no set-up timed', 'a cover due', 'work beside the thread'].entries()) {
      const work = {};
      if (i === 1) anew(header({ bodyRoot: Buffer.alloc(48, 0xb1) }));
      t += pow.COVER_EVERY_MS;
      if (i === 2) ledgerRules.BESIDE.add(work);
      try {
        // Several nonces of one search: one key, set up once.
        const [before, builds, seen] = [pow.powStats(), hashKeyBuilds(), looks];
        for (let nonce = 1n; nonce <= 3n; nonce += 1n) {
          const h = header({ nonce, bodyRoot: Buffer.alloc(48, 0xb2 + i) });
          assert.deepEqual(pow.shearHashPow(h), shearHash(h), what);
        }
        assert.deepEqual([pow.powStats(), hashKeyBuilds() - builds, looks - seen], [{ ...before, hashed: before.hashed + 3, kept: before.kept + 3 }, 1, 0], what);
      } finally {
        ledgerRules.BESIDE.delete(work);
      }
    }
    // (The control: the next nonce, for a check, with a cover made first or its set-up waited out.)
    anew(header({ bodyRoot: Buffer.alloc(48, 0xb5) }));
    const before = pow.powStats();
    timedHash(header({ nonce: 2n, bodyRoot: Buffer.alloc(48, 0xb5) }));
    assert.deepEqual([pow.powStats().waited - before.waited, pow.powStats().covered - before.covered], [1, 0]);
  } finally {
    pow.powClock.now = clock;
    setHashBackend(was);
  }
});

test('with the ShearHash addon loaded: the cover that is timed once a minute is made by a hash made anew and never by a timed hash of the node, kept or not; the first hash of a backend makes its two covers either way', () => {
  assert.equal(hashBackendKind(), 'native');
  const anew = pow.shearHashPow[ledgerRules.HASH_ANEW];
  const clock = pow.powClock.now;
  const was = hashBackendName();
  let t = 0;
  let nonce = 0x5000n;
  // The covers this hash of a header with a new key makes.
  const covers = (hash, kept) => {
    const before = pow.powStats();
    hash(header({ nonce: nonce++, bodyRoot: createHash('sha384').update(String(nonce)).digest() }), kept);
    const stats = pow.powStats();
    assert.deepEqual([stats.hashed - before.hashed, stats.kept - before.kept], [1, kept ? 1 : 0]);
    return stats.covered - before.covered;
  };
  try {
    pow.powClock.now = () => {
      t += 1;
      return t;
    };
    for (const [what, hash, periodic] of [['made anew', anew, 1], ['timed', timedHash, 0]]) {
      // On a backend with no set-up timed on it: two covers, once.
      setHashBackend(was);
      covers(anew, true);
      setHashBackend(was === 'jit' ? 'interpreter' : 'jit');
      assert.deepEqual([covers(hash, false), covers(hash, true), covers(hash, false), covers(hash, true)], [2, 0, 0, 0], `${what}, another backend`);
      // A minute after the last cover: one, by a hash made anew alone, whatever it keeps.
      t += pow.COVER_EVERY_MS;
      assert.deepEqual([covers(hash, false), covers(hash, false), covers(hash, true)], [periodic, 0, 0], `${what}, a minute on`);
      t += pow.COVER_EVERY_MS;
      assert.deepEqual([covers(hash, true), covers(hash, false)], [periodic, 0], `${what}, another minute on`);
      // (What a timed hash left for it, the next hash made anew makes.)
      assert.equal(covers(anew, false), periodic ? 0 : 1, `${what}, then one made anew`);
    }
  } finally {
    pow.powClock.now = clock;
    setHashBackend(was);
  }
});

test('with the ShearHash addon loaded: a wait learnt while the host was slow does not stay: after five set-ups in a row that were made and were quicker than the wait takes for one, the times are taken anew; headers whose key is in place never bring that about', () => {
  assert.equal(hashBackendKind(), 'native');
  const anew = pow.shearHashPow[ledgerRules.HASH_ANEW];
  const clock = pow.powClock.now;
  const builds = pow.powProbe.builds;
  const was = hashBackendName();
  let t = 0;
  let step = 400;
  let nonce = 0x7000n;
  const fresh = () => header({ nonce: nonce++, bodyRoot: createHash('sha384').update(`slow ${nonce}`).digest() });
  // One timed hash of a header with a new key: [did it wait, covers made].
  const one = () => {
    const before = pow.powStats();
    timedHash(fresh(), false);
    const stats = pow.powStats();
    return [stats.waited - before.waited, stats.covered - before.covered];
  };
  try {
    // (Each look at the clock is `step` later: a set-up, a cover and a wait each take that.)
    pow.powClock.now = () => {
      t += step;
      return t;
    };
    // The times are first taken on a slow host: 400 a set-up, or 700 (however slow it was).
    for (const slow of [400, 700]) {
      // (Five set-ups timed at that speed: all the times kept are slow.)
      step = slow;
      for (let i = 0; i < pow.COVER_SAMPLES; i++) anew(fresh(), false);
      // The host is quick again: 160 a set-up, under 0.6 of the wait. Five are waited out, the
      // next takes the times anew (its two covers, once), and from then on none waits.
      step = 160;
      const seen = [];
      for (let i = 0; i < 20; i++) seen.push(one());
      assert.deepEqual(seen.slice(0, pow.COVER_SAMPLES), Array(pow.COVER_SAMPLES).fill([1, 0]), `the first five wait, after ${slow}`);
      assert.deepEqual(seen[pow.COVER_SAMPLES][1], 2, `the next takes the times anew, after ${slow}`);
      assert.deepEqual(seen.slice(pow.COVER_SAMPLES + 1), Array(20 - pow.COVER_SAMPLES - 1).fill([0, 0]), `and none waits after, after ${slow}`);
    }
    // Headers whose key is in place (no set-up made) wait every time and never take the times anew.
    step = 400;
    for (let i = 0; i < pow.COVER_SAMPLES; i++) anew(fresh(), false);
    step = 160;
    const made = builds();
    pow.powProbe.builds = () => made;
    for (let i = 0; i < 12; i++) assert.deepEqual(one(), [1, 0], `key in place, ${i}`);
  } finally {
    pow.powProbe.builds = builds;
    pow.powClock.now = clock;
    setHashBackend(was);
  }
});

test('with the ShearHash addon loaded: the set-up a header with its key in place did not need is waited out for the middle one of the last five set-ups timed: the first hash of a backend is not counted, one slow one does not set the wait, and on a slow host the wait is as long as a set-up is there (C-894 item 3, C-897 item 1)', () => {
  // The wait was the quickest of the last five covers, never more than 460 ms, and the
  // first cover of a process, which is slow, was one of them. On a host where a set-up
  // takes longer than 460 ms a header with its key in place was then answered sooner
  // than one with a new key, which is what the wait is there to hide. Now: every hash
  // made anew that set its key up is timed; the wait is the middle one of the last five
  // such times; and it is never more than twice the quickest of them, or twice what a
  // share's check is taken to cost where that is more.
  assert.equal(hashBackendKind(), 'native');
  assert.deepEqual([pow.ANEW_CHECK_MS, pow.ANEW_WAIT_TIMES, pow.COVER_SAMPLES, pow.ANEW_WAIT_MAX_MS], [PEER.shareCheckMs, 2, 5, undefined]);
  const anew = pow.shearHashPow[ledgerRules.HASH_ANEW];
  const was = hashBackendName();
  const clock = pow.powClock.now;
  // The test's clock: one ms for each look at it, and more when the test says so (a
  // hash is looked at twice, before it and after).
  let t = 0;
  let add = [];
  let n = 0x1000n;
  let root = 0xa0;
  // A header with a key that is new, made anew, is made to take so long.
  // (The clock is looked at once before each hash made anew, to see whether a cover is
  // due: the first 0.)
  const setUp = (ms) => {
    add.push(0, 0, ms - 1);
    const [builds, before] = [hashKeyBuilds(), pow.powStats().waited];
    anew(header({ nonce: n++, bodyRoot: Buffer.alloc(48, root++) }));
    assert.deepEqual([hashKeyBuilds() > builds, pow.powStats().waited], [true, before]);
  };
  // How long a new header with its key in place is made to take.
  const waits = () => {
    const at = root++;
    shearHash(header({ nonce: n++, bodyRoot: Buffer.alloc(48, at) }));
    add = [];
    const [from, before, builds] = [t, pow.powStats().waited, hashKeyBuilds()];
    anew(header({ nonce: n++, bodyRoot: Buffer.alloc(48, at) }));
    assert.equal(hashKeyBuilds(), builds);
    return [t - from, pow.powStats().waited - before];
  };
  const near = (got, ms, what) => assert.ok(got[1] === 1 && Math.abs(got[0] - ms) <= 6, `${what}: waited ${got[0]} ms, ${ms} looked for`);
  try {
    // (Another backend, with no set-up timed on it. On this one, set-ups of 5 seconds
    // first: the times of one backend are forgotten on another.)
    anew(header({ nonce: n++, bodyRoot: Buffer.alloc(48, 0x6f) }));
    pow.powClock.now = () => {
      t += 1 + (add.shift() ?? 0);
      return t;
    };
    for (let i = 0; i < 5; i++) {
      add.push(0, 0, 4999);
      anew(header({ nonce: n++, bodyRoot: Buffer.alloc(48, root++) }));
    }
    setHashBackend(was === 'jit' ? 'interpreter' : 'jit');
    // The first hash on a backend is slow (1500 ms), and is not counted: the one timed
    // after it (200 ms) is, and the header's own (200 ms).
    add = [0, 0, 1499, 0, 199];
    const covered = pow.powStats().covered;
    add.push(0, 199);
    anew(header({ nonce: n++, bodyRoot: Buffer.alloc(48, root++) }));
    assert.equal(pow.powStats().covered, covered + 2);
    near(waits(), 200, 'the first hash of a backend is not counted');
    // One slow set-up, and a second: the middle one of 200, 200, 1500, 1500 is 200.
    setUp(1500);
    near(waits(), 200, 'one slow set-up');
    setUp(1500);
    near(waits(), 200, 'two slow set-ups');
    // A third: the middle one is 1500, and the wait is twice a share's check at the
    // most while a quick one is among the five.
    setUp(1500);
    near(waits(), 2 * PEER.shareCheckMs, 'three slow set-ups of five');
    setUp(1500);
    near(waits(), 2 * PEER.shareCheckMs, 'four of five');
    // A host on which a set-up takes 1500 ms: all five do, and that is the wait. A
    // header with its key in place is not sooner than one with a new key.
    setUp(1500);
    near(waits(), 1500, 'a slow host');
    // The host grows quicker: a set-up of 300 ms is less than 0.6 of the wait, is taken
    // for none (its key in place), is waited out and is not timed.
    assert.deepEqual([pow.KEY_IN_PLACE, pow.COVER_EVERY_MS], [0.6, 60_000]);
    add = [0, 0, 299];
    let before = pow.powStats();
    anew(header({ nonce: n++, bodyRoot: Buffer.alloc(48, root++) }));
    assert.deepEqual([pow.powStats().waited, pow.powStats().covered], [before.waited + 1, before.covered]);
    near(waits(), 1500, 'a quick set-up is not timed');
    // A minute after the last cover one more is hashed, before the header that comes
    // then, and timed: 300 ms each. After three of them the middle one of the five is 300.
    for (let i = 0; i < 3; i++) {
      t += 60_000;
      add = [0, 0, 299, 0, 299];
      before = pow.powStats();
      anew(header({ nonce: n++, bodyRoot: Buffer.alloc(48, root++) }));
      assert.equal(pow.powStats().covered, before.covered + 1, `the ${i + 1}th minute`);
      // (With a quick one among the five the wait is twice it at the most: 600.)
      near(waits(), i < 2 ? 600 : 300, `after ${i + 1} covers of 300 ms`);
    }
    // And not before the next minute is over.
    before = pow.powStats();
    setUp(300);
    assert.equal(pow.powStats().covered, before.covered);
    // A header with its key in place that took long all the same (a pause of the
    // runtime: five seconds, three times): no key was set up for it, and its time is no
    // set-up's.
    for (let i = 0; i < 3; i++) {
      const at = root++;
      shearHash(header({ nonce: n++, bodyRoot: Buffer.alloc(48, at) }));
      add = [0, 0, 4999];
      const builds = hashKeyBuilds();
      anew(header({ nonce: n++, bodyRoot: Buffer.alloc(48, at) }));
      assert.equal(hashKeyBuilds(), builds);
    }
    near(waits(), 300, 'slow hashes with the key in place');
  } finally {
    pow.powClock.now = clock;
    setHashBackend(was);
  }
});

test('with the ShearHash addon loaded: a stem share costs a node one key set-up, a new one, a copy of one it holds and the open copy of one it holds alike (C-885, C-893)', async () => {
  assert.equal(hashBackendKind(), 'native');
  const clock = newClock();
  const n = await peerNode(clock, { name: 'n', random: () => 0.5, node: { shareHash: pow.shearHashPow } });
  await rogue(n, { listen: true });
  // A share made elsewhere on real ShearHash, on the chain the node is on.
  const s = devNode({ shareHash: pow.shearHashPow });
  const timeMs = s.node.tip.timeMs + 60_000n;
  clock.ms = timeMs;
  const made = s.node.candidate({ timeMs, seats: [] });
  const share = honestDagShare({ dag: s.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs });
  const say = peerSay.relay('share', share.wire, true);
  // (Making the share hashed its header last, in this process: its key is the one in
  // place and its hash is kept, as at a node that holds the share.)
  // (And the time of a set-up was taken on this backend before.)
  pow.shearHashPow[ledgerRules.HASH_ANEW](header({ nonce: 0x99n, bodyRoot: Buffer.alloc(48, 0x99) }));
  const before = pow.powStats();
  const builds = hashKeyBuilds();
  // (All the peers are there before any check is made: a connection that comes after one
  // starts owing it, and is not read until its own part has made that up. C-867 item 6.)
  const first = await rogue(n, { from: '127.0.1.1' });
  const second = await rogue(n, { from: '127.0.2.1' });
  const third = await rogue(n, { from: '127.0.3.1' });
  first.send(say);
  await settled(() => n.peers.stem.size === 1, 'held');
  // (One key set-up, or the wait for one where the share's key was in place: `cost`.)
  const cost = () => hashKeyBuilds() - builds + pow.powStats().waited - before.waited;
  assert.deepEqual([pow.powStats().covered, pow.powStats().hashed, cost()], [before.covered, before.hashed + 1, 1]);
  // A copy, from another address group, of the share the node now holds.
  second.send(say);
  await settled(() => pow.powStats().hashed === before.hashed + 2, 'answered');
  await pause(50);
  // One key set-up for the copy, as for the first.
  assert.deepEqual([pow.powStats().covered, pow.powStats().hashed, cost(), n.peers.stem.size, n.faults(), first.closed, second.closed, T.share > 0], [before.covered, before.hashed + 2, 2, 1, [], null, null, true]);
  // The share comes in the open while the node holds it: checked anew, one key set-up
  // again, as at a node that never saw it (C-893, C-894 item 1).
  third.send(peerSay.relay('share', share.wire, false));
  await settled(() => n.node.shares.size === 1, 'in the open');
  assert.deepEqual([pow.powStats().covered, pow.powStats().hashed, cost(), n.peers.stem.size, n.faults()], [before.covered, before.hashed + 3, 3, 0, []]);
  // A share the node never saw, in the open, whose key is the one in place and whose
  // hash this process keeps (it was made here, last): checked the same way, anew, with
  // the set-up waited out. (C-898 item 1. Before, a share that was not held went the
  // plain way: here no hash at all, and with only its key in place a hash and no
  // set-up, where a node that held it waited one out.)
  const other = honestDagShare({ dag: s.node.dag, keys: walletKeys(), tier: shareFloorTier(made.bits), template: made.template, timeMs });
  const mid = pow.powStats();
  const midBuilds = hashKeyBuilds();
  third.send(peerSay.relay('share', other.wire, false));
  await settled(() => n.node.shares.size === 2, 'the second in the open');
  assert.deepEqual([pow.powStats().hashed - mid.hashed, pow.powStats().reused - mid.reused, pow.powStats().waited - mid.waited, hashKeyBuilds() - midBuilds, n.faults()], [1, 0, 1, 0, []]);
});

test('with the ShearHash addon loaded: a key set up by another part of the process while a header with its key in place is hashed is not taken for the header\'s own: the wait is not left out, and the time is no set-up\'s (C-898 item 1)', () => {
  // The addon counts every key set-up of the process: those made for a hash, and those a
  // miner makes ahead of time on a thread of its own. A hash made anew took its key to
  // have been set up whenever that count rose while it ran: a set-up made elsewhere in
  // that time let a header with its key in place go without its wait, and put its short
  // time among the set-ups timed. A set-up is the header's own only when the count rose
  // and the hash took a set-up's time (more than `KEY_IN_PLACE` of the wait).
  assert.equal(hashBackendKind(), 'native');
  assert.equal(typeof pow.powProbe?.builds, 'function');
  const anew = pow.shearHashPow[ledgerRules.HASH_ANEW];
  const clock = pow.powClock.now;
  const builds = pow.powProbe.builds;
  let t = 0;
  let add = [];
  let n = 0x3000n;
  let root = 0x30;
  const was = hashBackendName();
  try {
    anew(header({ nonce: n++, bodyRoot: Buffer.alloc(48, 0x2f) }));
    setHashBackend(was === 'jit' ? 'interpreter' : 'jit');
    pow.powClock.now = () => {
      t += 1 + (add.shift() ?? 0);
      return t;
    };
    // Set-ups of 200 ms here: the two that time the backend, and the header's own.
    add = [0, 0, 199, 0, 199, 0, 199];
    anew(header({ nonce: n++, bodyRoot: Buffer.alloc(48, root++) }));
    // A header with its key in place, hashed in 20 ms, while a key is set up elsewhere
    // (the count rises by one during every hash from here).
    let extra = 0;
    let looks = 0;
    pow.powProbe.builds = () => builds() + (looks++ % 2 === 1 ? ++extra : extra);
    const inPlace = () => {
      const at = root++;
      shearHash(header({ nonce: n++, bodyRoot: Buffer.alloc(48, at) }));
      add = [0, 0, 19];
      const [from, before, real] = [t, pow.powStats().waited, hashKeyBuilds()];
      anew(header({ nonce: n++, bodyRoot: Buffer.alloc(48, at) }));
      assert.equal(hashKeyBuilds(), real);
      return [t - from, pow.powStats().waited - before];
    };
    // Each waits its set-up out, 200 ms, however many there are: the 20 ms are not
    // timed as set-ups.
    for (let i = 0; i < 8; i++) {
      const got = inPlace();
      assert.ok(got[1] === 1 && Math.abs(got[0] - 200) <= 6, `the ${i + 1}th: waited ${got[0]} ms`);
    }
    // A header whose own key is set up, while one is set up elsewhere too: timed as ever.
    add = [0, 0, 299];
    const waited = pow.powStats().waited;
    anew(header({ nonce: n++, bodyRoot: Buffer.alloc(48, root++) }));
    assert.equal(pow.powStats().waited, waited);
  } finally {
    pow.powProbe.builds = builds;
    pow.powClock.now = clock;
    setHashBackend(was);
  }
});
