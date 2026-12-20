// The node under load and under fault (owner ruling C-845 item 5, lane findings on Slice 4):
// what the verifier memo keeps, the order of the mempool's and the node's checks, what the node
// stores, and a node that stops when its own state is not what the header said.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { RHO_PER_SHE, QR_REGTEST_BOOK as BOOK } from './qr/params.js';
import { publicInputs } from './qr/tx.js';
import {
  walletKeys, devNode, honestNodeMiner, honestNodeBlock, attackNodeBlock, honestDagShare, honestQClaim, honestQTx,
  referenceVerifySpend, referenceProofWire,
} from './qr/dev_kit.js';

const hex = (b) => b.toString('hex');

// A developer node whose spend verifier counts its calls and can be told what to answer.
function scene(opts = {}) {
  const dial = { calls: 0, answer: null, wire: 0 };
  const verifySpend = (pub, proof) => {
    dial.calls += 1;
    return dial.answer ?? referenceVerifySpend(pub, proof);
  };
  const proofWire = (proof) => {
    dial.wire += 1;
    return referenceProofWire(proof);
  };
  const { node, clock } = devNode({ verifiers: { verifySpend }, proofWire, ...opts });
  const alice = walletKeys();
  const bob = walletKeys();
  const miner = honestNodeMiner({ node, keys: alice, clock });
  const s = { node, clock, alice, bob, miner, dial };
  s.fund = (n) => {
    while (miner.credits.length < n) miner.mine();
    miner.settle();
    const { d, addr } = alice.address(0);
    const claims = miner.credits.splice(0, n).map((credit) => honestQClaim({ ledger: node.ledger, shares: [credit], addr, fee: 1n }));
    for (const c of claims) assert.deepEqual(node.submitTx(c.tx), { ok: true });
    const mined = miner.mineHeld({ limit: node.ledger.blockBytesLimit() });
    assert.equal(mined.txs.length, n);
    miner.settle();
    return claims.map((c) => ({ keys: alice, note: { ...c.note, d }, index: miner.placed(mined, c.tx).positions[0] }));
  };
  s.spend = (coin, fee = 100n, value = 1_000n) => honestQTx({
    ledger: node.ledger, inputs: [coin], fee,
    outputs: [{ addr: bob.address(1).addr, value }, { addr: alice.address(2).addr, value: coin.note.value - value - fee }],
  }).tx;
  return s;
}

test('the node remembers a verdict on a proof, never a verifier that could not give one', () => {
  const s = scene();
  const [a, b, c] = s.fund(3).map((coin) => s.spend(coin));
  const { dial, node } = s;

  // The verifier could not run: refused now, and asked again the next time.
  dial.answer = { ok: false, reason: 'verifier_error' };
  dial.calls = 0;
  assert.deepEqual(node.submitTx(a), { ok: false, reason: 'spend_proof:verifier_error' });
  assert.deepEqual(node.submitTx(a), { ok: false, reason: 'spend_proof:verifier_error' });
  assert.equal(dial.calls, 2);
  dial.answer = null;
  assert.deepEqual(node.submitTx(a), { ok: true });
  assert.equal(dial.calls, 3);
  // Public inputs it could not write are no verdict either.
  dial.answer = { ok: false, reason: 'public_inputs' };
  assert.deepEqual(node.submitTx(b), { ok: false, reason: 'spend_proof:public_inputs' });
  dial.answer = null;
  assert.deepEqual(node.submitTx(b), { ok: true });
  assert.equal(dial.calls, 5);

  // A proof that verified is not checked again: not by the template, not by the block.
  // (R163: one block names a and b, the block after it holds them.)
  s.miner.mineHeld();
  assert.equal(node.mempool.size, 0);
  assert.equal(dial.calls, 5);

  // A refusal is a verdict: the same proof for the same public inputs is not checked twice.
  dial.answer = { ok: false, reason: 'refused' };
  assert.deepEqual(node.submitTx(c), { ok: false, reason: 'spend_proof:refused' });
  dial.answer = null;
  assert.deepEqual(node.submitTx(c), { ok: false, reason: 'spend_proof:refused' });
  assert.equal(dial.calls, 6);
});

test('the verifier memo drops the verdict used longest ago, one at a time', () => {
  const s = scene({ verifyMemo: 2 });
  const [a, b, c] = s.fund(3).map((coin) => s.spend(coin));
  const { dial, node } = s;
  const refused = { ok: false, reason: 'spend_proof:refused' };
  dial.answer = { ok: false, reason: 'refused' };
  dial.calls = 0;
  assert.deepEqual(node.submitTx(a), refused);
  assert.deepEqual(node.submitTx(b), refused);
  assert.equal(dial.calls, 2);
  // a is used again, so b is now the one used longest ago.
  assert.deepEqual(node.submitTx(a), refused);
  assert.equal(dial.calls, 2);
  // c takes b's place. a is still remembered.
  assert.deepEqual(node.submitTx(c), refused);
  assert.equal(dial.calls, 3);
  assert.deepEqual(node.submitTx(a), refused);
  assert.equal(dial.calls, 3);
  assert.deepEqual(node.submitTx(b), refused);
  assert.equal(dial.calls, 4);
});

test('the mempool refuses a conflict before any proof is checked, and orders equal rates by digest, not arrival', () => {
  const s = scene();
  const coins = s.fund(4);
  const { dial, node } = s;
  const first = s.spend(coins[0]);
  assert.deepEqual(node.submitTx(first), { ok: true });

  // Three more at the same levy and size, handed over in descending order of digest.
  const digest = (tx) => hex(publicInputs(tx, BOOK).digest);
  const more = coins.slice(1).map((coin) => s.spend(coin)).sort((x, y) => (digest(x) < digest(y) ? 1 : -1));
  for (const tx of more) assert.deepEqual(node.submitTx(tx), { ok: true });
  const want = [first, ...more].map(digest).sort();
  // R163: a block names them in the mempool's order; the candidate after it holds that list.
  s.miner.mine();
  assert.deepEqual(node.candidate({ timeMs: node.tip.timeMs + 90_000n }).txs.map(digest), want);
});

test('after a block the mempool checks nullifiers and anchors of what it holds, not their proofs again', () => {
  // A memo of one verdict: the first transaction's verdict is gone when the second is in.
  const s = scene({ verifyMemo: 1 });
  const coins = s.fund(3);
  const { dial, node } = s;
  const [a, b, c] = coins.map((coin) => s.spend(coin));
  assert.deepEqual(node.submitTx(a), { ok: true });
  assert.deepEqual(node.submitTx(b), { ok: true });
  dial.calls = 0;
  // An empty block: both stay, and no proof is checked for it.
  const empty = s.miner.mine({ limit: 0 });
  assert.equal(empty.txs.length, 0);
  assert.equal(node.mempool.size, 2);
  assert.equal(dial.calls, 0);
  // What a block spent still leaves: a block with another spend of a's coin.
  assert.deepEqual(node.submitTx(c), { ok: true });
  const mined = s.miner.mineHeld();
  assert.equal(mined.txs.length, 3);
  assert.equal(node.mempool.size, 0);
});

test('a block is refused on its header before its body is hashed or a proof is checked', () => {
  const s = scene();
  const [coin] = s.fund(1);
  const { dial, node } = s;
  assert.deepEqual(node.submitTx(s.spend(coin)), { ok: true });
  // R163: a block names the spend first, so the blocks under test hold it.
  s.miner.mine();
  const opts = { node, keys: s.alice, tier: 3 };
  const low = attackNodeBlock(opts, 'work', 'unmet');
  const elsewhere = attackNodeBlock(opts, 'prev', randomBytes(48));
  assert.equal(low.txs.length, 1);
  s.clock.ms = low.block ? node.tip.timeMs + 90_000n : s.clock.ms;
  dial.calls = 0;
  dial.wire = 0;
  assert.equal(node.acceptBlock(low.block).reason, 'block_work');
  assert.equal(node.acceptBlock(elsewhere.block).reason, 'block_orphan');
  assert.equal(dial.wire, 0, 'no body was hashed');
  assert.equal(dial.calls, 0, 'no proof was checked');
  // The honest block of the same transactions is taken.
  const made = honestNodeBlock(opts);
  assert.equal(node.acceptBlock(made.block).ok, true);
});

test('the node stores its own copy of a block: a caller that changes its bytes afterwards changes nothing', () => {
  const s = scene();
  const [coin] = s.fund(1);
  const { node } = s;
  assert.deepEqual(node.submitTx(s.spend(coin)), { ok: true });
  // R163: a block names the spend first and seats bob's share (SY-15 A), so the block after it
  // holds the spend and commits the share.
  const share = honestDagShare({ dag: node.dag, keys: s.bob, tier: 0, template: node.candidate({ timeMs: node.tip.timeMs + 90_000n }).template });
  const seating = s.miner.mine({ seats: [share] });
  const made = s.miner.mine();
  const height = node.height;
  const copy = (v) => (Buffer.isBuffer(v) ? Buffer.from(v) : Array.isArray(v) ? v.map(copy) : v !== null && typeof v === 'object' ? Object.fromEntries(Object.entries(v).map(([k, x]) => [k, copy(x)])) : v);
  const before = copy(node.block(height));
  const seatedBefore = copy(node.block(height - 1));
  assert.deepEqual([seating.block.seats.length, made.block.shares.length, made.block.txs.length], [1, 1, 1]);
  assert.equal(node.checkBody(height, node.block(height).body).ok, true);

  const { block } = made;
  block.header[5] ^= 1;
  block.template.dagRoot[0] ^= 1;
  block.template.noteRoot[0] ^= 1;
  block.shares[0].header[9] ^= 1;
  block.shares[0].coinbase.commitment[0] ^= 1;
  block.shares[0].template.dagRoot[0] ^= 1;
  block.txs[0].cts[0][0] ^= 1;
  block.coinbase.commitment[0] ^= 1;
  seating.block.seats[0].header[9] ^= 1;
  seating.block.seats[0].coinbase.commitment[0] ^= 1;
  seating.block.seats[0].template.dagRoot[0] ^= 1;
  assert.deepEqual(node.block(height), before);
  assert.deepEqual(node.block(height - 1), seatedBefore);
  assert.equal(node.checkBody(height, node.block(height).body).ok, true);
  assert.deepEqual(node.stateOf(height).dagRoot, before.template.dagRoot);
});

test('a node whose state is not what the header said stops: it takes no block, no transaction and gives no template', () => {
  const s = scene();
  const [coin] = s.fund(1);
  const { node } = s;
  assert.equal(node.halted, null);
  const made = honestNodeBlock({ node, keys: s.alice, tier: 3 });
  s.clock.ms = node.tip.timeMs + 90_000n;
  // A fault in the rules, stood in for here: the ledger says it holds another count than the
  // one the header committed to.
  const state = node.ledger.state.bind(node.ledger);
  node.ledger.state = () => ({ ...state(), nullifiers: 999n });
  assert.deepEqual(node.acceptBlock(made.block), { ok: false, reason: 'node_halted', index: -1 });
  assert.equal(node.halted, 'qr_payout_state');
  node.ledger.state = state;
  // It stays stopped.
  assert.deepEqual(node.submitTx(s.spend(coin)), { ok: false, reason: 'node_halted' });
  assert.deepEqual(node.candidate({ timeMs: node.tip.timeMs + 90_000n }), { ok: false, reason: 'node_halted', index: -1 });
  assert.deepEqual(node.acceptBlock(made.block), { ok: false, reason: 'node_halted', index: -1 });
  assert.equal(node.mempool.size, 0);
});

test('a check can be made anew: the remembered verdict is passed over for that check, and the memo stays in use', () => {
  // For a check whose cost must not tell whether the node has seen the proof before
  // (peer.js: a stem copy of a transaction the node holds on its stem).
  const s = scene({ verifyMemo: 1 });
  const [a] = s.fund(1).map((coin) => s.spend(coin));
  const { dial, node } = s;
  const check = () => node.ledger.checkBlock([a]).ok;
  dial.calls = 0;
  assert.deepEqual([check(), check(), dial.calls], [true, true, 1]);
  assert.deepEqual([node.verifyAnew(check), dial.calls], [true, 2]);
  assert.deepEqual([check(), dial.calls], [true, 2]);
  // What the verifier says anew is what is remembered from then on.
  dial.answer = { ok: false, reason: 'refused' };
  assert.deepEqual([node.verifyAnew(check), dial.calls], [false, 3]);
  dial.answer = null;
  assert.deepEqual([check(), dial.calls], [false, 3]);
  assert.deepEqual([node.verifyAnew(check), check(), dial.calls], [true, true, 4]);
  // A check that throws leaves the memo in use.
  assert.throws(() => node.verifyAnew(() => { throw new Error('stop'); }), /stop/);
  assert.deepEqual([check(), dial.calls], [true, 4]);
  // A verdict made anew takes the place of the one remembered for that proof: no other
  // verdict is dropped for it from a full memo.
  const two = scene({ verifyMemo: 2 });
  const [x, y] = two.fund(2).map((coin) => two.spend(coin));
  const on = (tx) => () => two.node.ledger.checkBlock([tx]).ok;
  two.dial.calls = 0;
  assert.deepEqual([on(y)(), on(x)(), two.node.verifyAnew(on(x)), two.dial.calls], [true, true, true, 3]);
  assert.deepEqual([on(y)(), on(x)(), two.dial.calls], [true, true, 3]);
});
