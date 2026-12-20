// The public testnet's pinned genesis (Owner GO, card G; C-1165): the header id, the time and
// the opening note's commitment that the wallet pins too. The id follows from the other two, a
// node opened on the pin starts from that note without the start-payment code, and a node
// given the code that made a genesis and a node given that genesis's note are the same node.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QR_NETWORKS, QR_REGTEST, QR_REGTEST_BOOK, bookId, pinnedGenesis, withGenesis, genesisTimeMs, RHO_PER_SHE } from './qr/params.js';
import { genesisHeader, genesisHeaderOf, genesisAllocation, genesisAllocRho, headerId } from './qr/block.js';
import { QNode } from './qr/node.js';
import { RESERVE_REGTEST } from './qr/reserve.js';
import { encodePayCode } from './qr/pay_code.js';
import { deliveryKeys } from './qr/note_seal.js';
import { walletKeys } from './qr/tx_build.js';
import {
  referenceVerifySpend, referenceVerifyLock, referenceVerifyBatch, referenceVerifyClaim, referenceVerifyReserve,
  referenceProofBytes, referenceProofWire, referenceProofFromWire, devShareHash,
} from './qr/dev_kit.js';

const CUT_ID = 'f39e539f915c74e6949a7aa16730d373c4781bc823ebc2863c027015356a1eec01d2645b5d108d555b6a261b2eafeabb';
const CUT_NOTE = 'd64c7c80545f8dcc95c8d32246d3e73f5e0702bfa22ea36e2e5ada0647fb7ccf777ebeb89c5308a58ed5fc28d2a99d9d';
const CUT_BOOK = '2a78981f19c7443c457b635d75236c2dd81176ffed23e4fc45c194cb96a9a914c64edf4a70d4e4a37d94bcdf41d3323a';
const CUT_TIME = 1797726300000n;

// The stand-in verifiers of the developer kit are taken on the developer book only (ledger.js),
// so these nodes carry it: what a node checks of its genesis does not read the book. The node
// of the testnet's own book, with the real verifier, is started in
// sentinel/tests/test_sentinel_two_nodes.js.
function open(extra) {
  return new QNode({
    book: QR_REGTEST_BOOK,
    reserve: RESERVE_REGTEST,
    verifiers: {
      verifySpend: referenceVerifySpend,
      verifyLock: referenceVerifyLock,
      verifyBatch: referenceVerifyBatch,
      verifyClaim: referenceVerifyClaim,
      verifyReserve: referenceVerifyReserve,
    },
    proofBytes: referenceProofBytes,
    proofWire: referenceProofWire,
    proofFromWire: referenceProofFromWire,
    shareHash: devShareHash,
    ...extra,
  });
}

function pay() {
  const seed = Buffer.alloc(32, 0x5a);
  const keys = walletKeys(seed);
  const { d, addr } = keys.address(0);
  const to = deliveryKeys(seed, 0);
  return encodePayCode({ addr, d, xPublic: to.xPublic, hqcPublic: to.hqcPublic });
}

test('the testnet pin is the public cut, mainnet has a pin of its own, and no other network is pinned', () => {
  const pin = pinnedGenesis('testnet');
  assert.equal(pin.name, 'shear-testnet-q1');
  assert.equal(pin.id.toString('hex'), CUT_ID);
  assert.equal(pin.note.toString('hex'), CUT_NOTE);
  assert.equal(pin.timeMs, CUT_TIME);
  assert.equal(pin.bits, QR_NETWORKS.testnet.genesisBits);
  assert.equal(pin.book.toString('hex'), CUT_BOOK);
  assert.ok(pin.book.equals(bookId('shear-testnet-q1', pin.id)));
  // Mainnet is pinned too, as another chain (its pin in full: qr_mainnet_genesis.test.js).
  const main = pinnedGenesis('mainnet');
  assert.notEqual(main, null);
  assert.equal(main.name, 'shear-mainnet-q1');
  assert.ok(!main.id.equals(pin.id));
  assert.ok(!main.book.equals(pin.book));
  assert.throws(() => pinnedGenesis('regtest'), /qr_network/);
  assert.throws(() => pinnedGenesis('devnet'), /qr_network/);
  // Each call gives its own bytes: a caller that writes into them changes no pin.
  pin.id.fill(0);
  pin.note.fill(0);
  assert.equal(pinnedGenesis('testnet').id.toString('hex'), CUT_ID);
  assert.equal(pinnedGenesis('testnet').note.toString('hex'), CUT_NOTE);
});

test('the pinned id is the header of the pinned time, the day-0 bits and the pinned note', () => {
  const pin = pinnedGenesis('testnet');
  assert.ok(headerId(genesisHeaderOf({ timeMs: pin.timeMs, bits: pin.bits, note: pin.note })).equals(pin.id));
  // Any other time, bits or note is another header.
  assert.ok(!headerId(genesisHeaderOf({ timeMs: pin.timeMs + 1000n, bits: pin.bits, note: pin.note })).equals(pin.id));
  assert.ok(!headerId(genesisHeaderOf({ timeMs: pin.timeMs, bits: pin.bits + 1, note: pin.note })).equals(pin.id));
  assert.ok(!headerId(genesisHeaderOf({ timeMs: pin.timeMs, bits: pin.bits, note: Buffer.alloc(48, 1) })).equals(pin.id));
  assert.ok(!headerId(genesisHeaderOf({ timeMs: pin.timeMs, bits: pin.bits, note: null })).equals(pin.id));
  assert.throws(() => genesisHeaderOf({ timeMs: pin.timeMs, bits: pin.bits, note: Buffer.alloc(47) }), /genesis_note/);
  assert.throws(() => genesisHeaderOf({ timeMs: Number(pin.timeMs), bits: pin.bits, note: pin.note }), /qr_genesis/);
});

test('the header of a pay code is the header of its note', () => {
  const text = pay();
  const spec = { ...withGenesis(QR_NETWORKS.testnet, '2026-12-18T00:40:00Z'), genesisPay: text };
  const note = genesisAllocation(spec).cm;
  assert.ok(genesisHeader(spec).equals(genesisHeaderOf({ timeMs: genesisTimeMs(spec), bits: spec.genesisBits, note })));
  const bare = withGenesis(QR_NETWORKS.testnet, '2026-12-18T00:40:00Z');
  assert.ok(genesisHeader(bare).equals(genesisHeaderOf({ timeMs: genesisTimeMs(bare), bits: bare.genesisBits, note: null })));
});

test('a node opened on the pin starts from the pinned note, with no pay code', async () => {
  const pin = pinnedGenesis('testnet');
  const node = open({ name: pin.name, genesis: { id: pin.id, bits: pin.bits, timeMs: pin.timeMs }, genesisNote: pin.note });
  assert.equal(node.height, 0);
  assert.equal(node.ledger.tree.size, 1);
  assert.ok(node.genesis.id.equals(pin.id));
  assert.equal(node.network.genesisPay, null);
  assert.ok(node.network.genesisNote.equals(pin.note));
  // The supply at height 0 is the testnet's one allocation: 144,000 SHE.
  assert.equal(genesisAllocRho(pin.name), 144_000n * RHO_PER_SHE);
  const audit = await node.supplyAudit();
  assert.equal(audit.height, 0);
  assert.equal(audit.circulating, 144_000n * RHO_PER_SHE);
});

test('a node refuses a pinned note that its genesis id is not the header of', () => {
  const pin = pinnedGenesis('testnet');
  const genesis = { id: pin.id, bits: pin.bits, timeMs: pin.timeMs };
  const base = { name: pin.name };
  assert.throws(() => open({ ...base, genesis, genesisNote: Buffer.alloc(48, 7) }), /qr_node_genesis/);
  assert.throws(() => open({ ...base, genesis: { ...genesis, id: Buffer.alloc(48, 9) }, genesisNote: pin.note }), /qr_node_genesis/);
  assert.throws(() => open({ ...base, genesis: { ...genesis, timeMs: pin.timeMs + 1000n }, genesisNote: pin.note }), /qr_node_genesis/);
  assert.throws(() => open({ ...base, genesis: { ...genesis, bits: QR_REGTEST.genesisBits }, genesisNote: pin.note }), /qr_node_genesis/);
  // Not 48 bytes, or not bytes: no note.
  assert.throws(() => open({ ...base, genesis, genesisNote: pin.note.subarray(0, 47) }), /qr_node$/);
  assert.throws(() => open({ ...base, genesis, genesisNote: pin.note.toString('hex') }), /qr_node$/);
  // A note and a pay code together: one genesis has one source.
  assert.throws(() => open({ ...base, genesis, genesisNote: pin.note, genesisPay: pay() }), /qr_node$/);
  // A network with no allocation has no opening note.
  assert.throws(() => open({ ...base, name: 'shear-mainnet-q1', genesis, genesisNote: pin.note }), /qr_node$/);
});

test('a node given a pay code and a node given that code\'s note are one node', async () => {
  const text = pay();
  const spec = { ...withGenesis(QR_NETWORKS.testnet, '2026-12-18T00:40:00Z'), genesisPay: text };
  const id = headerId(genesisHeader(spec));
  const genesis = { id, bits: spec.genesisBits, timeMs: genesisTimeMs(spec) };
  const byCode = open({ name: spec.name, genesis, genesisPay: text });
  const byNote = open({ name: spec.name, genesis, genesisNote: genesisAllocation(spec).cm });
  assert.ok(byCode.genesis.id.equals(byNote.genesis.id));
  assert.ok(byCode.ledger.tree.rootAt().equals(byNote.ledger.tree.rootAt()));
  assert.ok(byCode.network.genesisNote.equals(byNote.network.genesisNote));
  assert.deepEqual(await byCode.supplyAudit(), await byNote.supplyAudit());
});
