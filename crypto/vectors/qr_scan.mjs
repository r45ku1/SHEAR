// The shared vector of a wallet's block scan on the new chain (R158; crypto/qr/scan.js): a short
// regtest chain built with the chain's own honest builders and developer node, every block as a
// wallet gets it (its 128-byte header and QNode.serveScan's result in its wire form, wire.js),
// and what scanBlock and noteCounts say of them. Blocks with every kind a scan-only body
// carries: claims, plain spends, a batch, a lock transaction, a Reserve transaction (a claim of
// its locked return), empty blocks, and a coinbase in each. Refusals: one thing changed in a good
// served body, a block put on a tree that misses a block, and wire bytes that are no value.
// noteCounts: a real note, and the same note with one field changed.
//
// The builders draw their secrets, blindings, ciphertexts and nonces at random, so the chain is
// new each time this runs: the vector records the bytes, not how they were made. What the file
// holds besides those bytes (every block's notes, positions and roots, every refusal reason,
// every noteCounts answer) is what the chain library says of those bytes, and
// crypto/qr_scan_vectors.test.js checks that it still says so (qrScanExpect). The wallet's Dart
// port reads the same file (wallet/test/qr_scan_vector_test.dart).
// Run it to write the file again after a rule change: node crypto/vectors/qr_scan.mjs
import fs from 'node:fs';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { wireEncode, wireDecode } from '../qr/wire.js';
import { scanBlock, noteCounts } from '../qr/scan.js';
import { NoteTree } from '../qr/tree.js';
import { pruneDelivery } from '../qr/block.js';
import { walletKeys, devNode, honestNodeMiner, honestQClaim, honestQTx, honestQBatch, honestQLockTx, honestLockStates, honestQReserve, attackServed } from '../qr/dev_kit.js';
import { RESERVE_PERIODS } from '../qr/reserve.js';

const hex = (b) => Buffer.from(b).toString('hex');
const unhex = (s) => Buffer.from(s, 'hex');
const sha384 = (b) => createHash('sha384').update(b).digest('hex');
// Deterministic wallet seeds: byte i is (seed + 11 i) mod 256.
const run = (n, seed) => Buffer.from(Array.from({ length: n }, (_, i) => (seed + 11 * i) & 0xff));
const flip = (b) => {
  const out = Buffer.from(b);
  out[0] ^= 1;
  return out;
};

// The chain: built with the honest builders on a developer node, every transaction through the kit.
function buildChain() {
  const { node, clock } = devNode();
  const { ledger } = node;
  const alice = walletKeys(run(32, 0x11));
  const bob = walletKeys(run(32, 0x77));
  const miner = honestNodeMiner({ node, keys: alice, clock });
  let next = 10;
  const fresh = () => alice.address((next += 1));
  // Send transactions and mine until a block holds them. Only the claims are settled after
  // (their notes are the coins of what follows); the rest need no newer anchor.
  const send = (txs, { settle = false } = {}) => {
    for (const tx of txs) {
      const r = node.submitTx(tx);
      if (!r.ok) throw new Error(`qr_scan_vector_submit:${r.reason}`);
    }
    const mined = miner.mineIn(txs, { limit: ledger.blockBytesLimit() });
    if (mined.txs.length !== txs.length) throw new Error('qr_scan_vector_split');
    const height = node.height;
    if (settle) miner.settle();
    return { mined, height, at: txs.map((tx) => miner.placed(mined, tx)) };
  };
  while (miner.credits.length < 13) miner.mine();
  miner.settle();
  const to = alice.address(0);
  // Claims: five of one share each, one of eight shares (enough to lock pi SHE).
  const claims = [...Array.from({ length: 5 }, () => miner.credits.splice(0, 1)), miner.credits.splice(0, 8)]
    .map((shares) => honestQClaim({ ledger, shares, addr: to.addr, fee: 10n }));
  const claimed = send(claims.map((c) => c.tx), { settle: true });
  const coins = claims.map((c, i) => ({ keys: alice, note: { ...c.note, d: to.d }, index: claimed.at[i].positions[0] }));
  const pay = (coin, toAddr) => ({ inputs: [coin], fee: 100n, outputs: [{ addr: toAddr, value: 1_000n }, { addr: fresh().addr, value: coin.note.value - 1_100n }] });
  // One plain spend to bob (the block the refusals are made from), then two plain spends in one
  // block, then a batch of two spends.
  const single = honestQTx({ ledger, ...pay(coins[0], bob.address(1).addr) });
  const singleAt = send([single.tx]);
  const twoSpends = [coins[1], coins[2]].map((coin) => honestQTx({ ledger, ...pay(coin, bob.address(2).addr) }));
  const twoAt = send(twoSpends.map((s) => s.tx));
  const batch = honestQBatch({ ledger, spends: [coins[3], coins[4]].map((coin) => pay(coin, bob.address(3).addr)) });
  const batchAt = send([batch.batch]);
  // A lock transaction: one lock of pi SHE, the rest back as change.
  const owner = fresh();
  const lockTx = honestQLockTx({ ledger, inputs: [coins[5]], locks: 1, unit: 0, owner: owner.addr, changeAddr: fresh().addr, fee: 100n });
  const locked = send([lockTx.tx]);
  const held = honestLockStates({ built: lockTx, positions: locked.at[0].lockPositions, terms: locked.mined.r.lockTerms, keys: alice, d: owner.d });
  // A Reserve transaction: the lock claims the locked return of its first full period.
  const period = ledger.reserve.epochBlocks / RESERVE_PERIODS;
  while (ledger.height < (Number(held[0].lock.next) + 1) * period) miner.mine();
  miner.settle();
  const reserve = honestQReserve({ ledger, mode: 'claim', lock: held[0], addr: fresh().addr, fee: 100n });
  const reserved = send([reserve.tx]);
  return { node, alice, single, singleAt, twoAt, batchAt, locked, reserved };
}

const KIND_ITEMS = { claim: 3, spend: 0, batch: 2, lock: 1, reserve: 4 };

// What the chain library says of the recorded bytes: each block scanned in order on one tree
// (its notes, the sha384 of each ciphertext, positions, the root after), each refusal on the tree
// as it stood before its block (reason; the tree unchanged), each junk wire's refusal, and each
// noteCounts answer. Pure in the bytes: the checker runs it again on the file.
export function qrScanExpect({ blocks, refusals, junk, noteCases }) {
  const tree = new NoteTree();
  const claimTree = new NoteTree();
  const outBlocks = [];
  const outRefusals = [];
  const pending = new Map();
  for (const r of refusals) pending.set(r.before, [...(pending.get(r.before) ?? []), r]);
  for (const b of blocks) {
    for (const r of pending.get(b.height) ?? []) {
      const size = tree.size;
      const root = tree.rootAt();
      const claimSize = claimTree.size;
      const claimRoot = claimTree.rootAt();
      const got = scanBlock(unhex(r.header), wireDecode(unhex(r.served)), tree, claimTree);
      if (got.ok !== false) throw new Error(`qr_scan_vector_refusal_ok:${r.name}`);
      if (tree.size !== size || !tree.rootAt().equals(root)) throw new Error(`qr_scan_vector_refusal_moved:${r.name}`);
      if (claimTree.size !== claimSize || !claimTree.rootAt().equals(claimRoot)) throw new Error(`qr_scan_vector_refusal_moved:${r.name}`);
      outRefusals.push({ name: r.name, reason: got.reason, sizeBefore: size, rootBefore: hex(root) });
    }
    const sizeBefore = tree.size;
    const served = wireDecode(unhex(b.served));
    const claimSizeBefore = claimTree.size;
    const got = scanBlock(unhex(b.header), served, tree, claimTree);
    if (!got.ok) throw new Error(`qr_scan_vector_block:${b.height}:${got.reason}`);
    outBlocks.push({
      height: b.height,
      sizeBefore,
      kinds: served.body.items.map((item) => item.kind),
      notes: got.notes.map((n) => ({ at: n.at, cm: hex(n.cm), ctSha384: sha384(n.ct), position: n.position })),
      rootAfter: hex(tree.rootAt()),
      claimSizeBefore,
      credits: got.credits.map((c) => ({ commitment: hex(c.commitment), amount: c.amount.toString(), position: c.position })),
      claimNullifiers: got.claimNullifiers.map(hex),
      claimRootAfter: hex(claimTree.rootAt()),
    });
  }
  if (outRefusals.length !== refusals.length) throw new Error('qr_scan_vector_refusal_place');
  const outJunk = junk.map((j) => {
    try {
      wireDecode(unhex(j.wire));
    } catch (e) {
      return { name: j.name, reason: e.message };
    }
    throw new Error(`qr_scan_vector_junk_read:${j.name}`);
  });
  const outCounts = noteCases.cases.map((c) => ({
    name: c.name,
    counts: noteCounts({ cm: unhex(noteCases.cm) }, { value: BigInt(c.note.value), asset: unhex(c.note.asset), addr: unhex(c.note.addr), rho: unhex(c.note.rho), r: unhex(c.note.r) }),
  }));
  return { blocks: outBlocks, refusals: outRefusals, junk: outJunk, noteCounts: outCounts };
}

// Wire bytes that are no value, each made from good bytes with one thing wrong.
function junkCases(good) {
  const tag = (...b) => Buffer.from(b);
  const u32 = (n) => {
    const b = Buffer.alloc(4);
    b.writeUInt32BE(n);
    return b;
  };
  let deep = tag(0x00);
  for (let i = 0; i < 9; i++) deep = Buffer.concat([tag(0x06), u32(1), deep]);
  const cases = [
    ['empty', Buffer.alloc(0)],
    ['cut short', good.subarray(0, good.length - 1)],
    ['a byte after the value', Buffer.concat([good, tag(0x00)])],
    ['an unknown tag', tag(0x08)],
    ['a number past 2^53 - 1', Buffer.concat([tag(0x03), Buffer.from('0020000000000000', 'hex')])],
    ['a whole number with a leading zero', tag(0x04, 0x02, 0x00, 0x01)],
    ['a whole number of 33 bytes', Buffer.concat([tag(0x04, 33), Buffer.alloc(33, 1)])],
    ['bytes longer than what is left', Buffer.concat([tag(0x05), u32(5), tag(1, 2, 3)])],
    ['a list counting more values than bytes left', Buffer.concat([tag(0x06), u32(3), tag(0x00, 0x00)])],
    ['lists nested nine deep', deep],
    ['record keys out of order', Buffer.concat([tag(0x07, 2, 1), Buffer.from('b'), tag(0x00, 1), Buffer.from('a'), tag(0x00)])],
    ['a record key twice', Buffer.concat([tag(0x07, 2, 1), Buffer.from('a'), tag(0x00, 1), Buffer.from('a'), tag(0x00)])],
    ['a record key with a character outside a-z A-Z 0-9', Buffer.concat([tag(0x07, 1, 1), Buffer.from('_'), tag(0x00)])],
    ['an empty record key', tag(0x07, 1, 0, 0x00)],
    ['a record key of 33 bytes', Buffer.concat([tag(0x07, 1, 33), Buffer.alloc(33, 0x61), tag(0x00)])],
  ];
  return cases.map(([name, wire]) => ({ name, wire: hex(wire) }));
}

export function qrScanVectors() {
  const c = buildChain();
  const { node } = c;
  const header = (h) => node.headers(h, h)[0];
  const blocks = [];
  for (let h = 1; h <= c.reserved.height; h++) {
    const served = node.serveScan(h);
    if (!served.ok) throw new Error(`qr_scan_vector_serve:${h}:${served.reason}`);
    blocks.push({ height: h, header: hex(header(h)), served: hex(wireEncode(served)) });
  }
  // Refusals, each on the tree as it stood before block `before`: the single spend's block with
  // one thing changed, and the block of two spends put on a tree that misses the single spend's
  // block.
  const h = c.singleAt.height;
  const good = node.serveScan(h);
  const refusal = (name, served, at = h) => ({ name, before: h, header: hex(header(at)), served: hex(wireEncode(served)) });
  const refusals = [
    refusal('proofs present: the whole body', node.serve(h)),
    refusal('proofs present: a proof put back beside its root', attackServed(good, 'proof', () => Buffer.alloc(8))),
    refusal('ciphertexts dropped', attackServed(good, 'body', pruneDelivery)),
    refusal('no template', attackServed(good, 'template', () => null)),
    refusal('a changed template field: the note root', attackServed(good, 'template.noteRoot', flip)),
    refusal('a changed template field: the item count', attackServed(good, 'template.items', (n) => n + 1n)),
    refusal('a changed coinbase', attackServed(good, 'coinbase.commitment', flip)),
    refusal('a changed core byte', attackServed(good, 'core', flip)),
    refusal('a changed ciphertext byte', attackServed(good, 'cts', (cts) => [flip(cts[0]), cts[1]])),
    refusal('another proof root', attackServed(good, 'body.proofRoot', flip)),
    refusal('an item left out', attackServed(good, 'body.items', (items) => items.slice(1))),
    refusal('no credits', (({ credits, ...rest }) => rest)(good)),
    refusal('a credit added', attackServed(good, 'credits', (cs) => [...cs, { commitment: Buffer.alloc(48, 7), amount: 1n }])),
    refusal('a credit with more than its commitment and amount', attackServed(good, 'credits', (cs) => [...cs.map((x) => ({ ...x, owner: Buffer.alloc(48) })), { commitment: Buffer.alloc(48, 7), amount: 1n, owner: Buffer.alloc(48) }])),
    refusal('a changed template field: the claim root', attackServed(good, 'template.claimRoot', flip)),
    refusal('a tree that misses a block: the block of two spends on the tree before the single spend', node.serveScan(c.twoAt.height), c.twoAt.height),
  ];
  const junk = junkCases(wireEncode(node.serveScan(1)));
  // noteCounts: bob's note of the single spend, opened as it was made, and with one field changed.
  const note = c.single.notes[0];
  const asNote = (n) => ({ value: n.value.toString(), asset: hex(n.asset), addr: hex(n.addr), rho: hex(n.rho), r: hex(n.r) });
  const noteCases = {
    cm: hex(c.single.tx.cms[0]),
    cases: [
      ['the note as it was made', note],
      ['one rho more', { ...note, value: note.value + 1n }],
      ['another asset', { ...note, asset: flip(note.asset) }],
      ['another owner', { ...note, addr: c.alice.address(9).addr }],
      ['another blinding', { ...note, r: flip(note.r) }],
      ['another rho', { ...note, rho: flip(note.rho) }],
    ].map(([name, n]) => ({ name, note: asNote(n) })),
  };
  const made = { blocks, refusals, junk, noteCases };
  const expect = qrScanExpect(made);
  return {
    about: 'Shared vector of the wallet block scan (R158): a regtest chain made by crypto/vectors/qr_scan.mjs with the honest builders of crypto/qr, read by crypto/qr/scan.js; checked by crypto/qr_scan_vectors.test.js and wallet/test/qr_scan_vector_test.dart.',
    kinds: KIND_ITEMS,
    blocks: blocks.map((b, i) => ({ ...b, ...expect.blocks[i] })),
    refusals: refusals.map((r, i) => ({ ...r, ...expect.refusals[i] })),
    junk: junk.map((j, i) => ({ ...j, ...expect.junk[i] })),
    noteCounts: { cm: noteCases.cm, cases: noteCases.cases.map((x, i) => ({ ...x, ...expect.noteCounts[i] })) },
  };
}

// The recorded bytes of a vector, without what the library says of them.
export function qrScanBytes(v) {
  return {
    blocks: v.blocks.map(({ height, header, served }) => ({ height, header, served })),
    refusals: v.refusals.map(({ name, before, header, served }) => ({ name, before, header, served })),
    junk: v.junk.map(({ name, wire }) => ({ name, wire })),
    noteCases: { cm: v.noteCounts.cm, cases: v.noteCounts.cases.map(({ name, note }) => ({ name, note })) },
  };
}

export const VECTOR_FILE = path.join(path.dirname(fileURLToPath(import.meta.url)), 'qr_scan.json');

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  fs.writeFileSync(VECTOR_FILE, `${JSON.stringify(qrScanVectors(), null, 1)}\n`);
  console.log(`wrote ${path.relative(process.cwd(), VECTOR_FILE)}`);
}
