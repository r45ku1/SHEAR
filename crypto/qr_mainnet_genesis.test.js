// Mainnet's pinned genesis (Owner ruling D1, 20 Dec 2026): the header of 2026-12-21T00:00:00Z
// at the day-0 bits (17) over an empty ledger. Mainnet opens with no allocation, so its pin has
// no opening note, and a node of it checks that its genesis id is that empty-ledger header.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QR_NETWORKS, QR_REGTEST, QR_REGTEST_BOOK, bookId, pinnedGenesis } from './qr/params.js';
import { genesisHeaderOf, genesisAllocRho, headerId } from './qr/block.js';
import { QNode } from './qr/node.js';
import { RESERVE_REGTEST } from './qr/reserve.js';
import {
  referenceVerifySpend, referenceVerifyLock, referenceVerifyBatch, referenceVerifyClaim, referenceVerifyReserve,
  referenceProofBytes, referenceProofWire, referenceProofFromWire, devShareHash,
} from './qr/dev_kit.js';

const MAINNET_ID = 'cd81cb4d46e7d662d032de67d477fcd47c639080c9a5c84c94256e977918983f1393ff8e4eb3fefe4ab00b1084a8d6ab';
const MAINNET_BOOK = '7b6920d26dc1ca72e6f45b0ee8ca118adfb4cb772625731934a641d6d10228626617e99c5e3dd75a1fcb79b574f33398';
const MAINNET_TIME = 1797811200000n;

// The developer kit's stand-in verifiers are taken on the developer book only (ledger.js); what
// a node checks of its genesis does not read the book.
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

test('the mainnet pin is the ruled start: its time, 17 bits, no opening note', () => {
  const pin = pinnedGenesis('mainnet');
  assert.notEqual(pin, null);
  assert.equal(pin.name, 'shear-mainnet-q1');
  assert.equal(pin.timeMs, MAINNET_TIME);
  assert.equal(pin.timeMs, BigInt(Date.parse('2026-12-21T00:00:00Z')));
  assert.equal(pin.bits, 0x00110000);
  assert.equal(pin.bits, 17 * 65536);
  assert.equal(pin.bits, QR_NETWORKS.mainnet.genesisBits);
  assert.equal(pin.note, null);
  assert.equal(pin.id.toString('hex'), MAINNET_ID);
  assert.equal(pin.book.toString('hex'), MAINNET_BOOK);
  assert.ok(pin.book.equals(bookId('shear-mainnet-q1', pin.id)));
  // Each call gives its own bytes.
  pin.id.fill(0);
  assert.equal(pinnedGenesis('mainnet').id.toString('hex'), MAINNET_ID);
});

test('the pinned id is the header of the pinned time and bits over an empty ledger', () => {
  const pin = pinnedGenesis('mainnet');
  assert.ok(headerId(genesisHeaderOf({ timeMs: pin.timeMs, bits: pin.bits, note: null })).equals(pin.id));
  assert.ok(!headerId(genesisHeaderOf({ timeMs: pin.timeMs + 1000n, bits: pin.bits, note: null })).equals(pin.id));
  assert.ok(!headerId(genesisHeaderOf({ timeMs: pin.timeMs, bits: pin.bits + 1, note: null })).equals(pin.id));
  assert.ok(!headerId(genesisHeaderOf({ timeMs: pin.timeMs, bits: pin.bits, note: Buffer.alloc(48, 1) })).equals(pin.id));
  // Mainnet and testnet are two chains.
  assert.ok(!pin.id.equals(pinnedGenesis('testnet').id));
  assert.ok(!pin.book.equals(pinnedGenesis('testnet').book));
});

test('mainnet opens with nothing: no allocation, an empty ledger, a supply of 0', async () => {
  assert.equal(genesisAllocRho('shear-mainnet-q1'), 0n);
  const pin = pinnedGenesis('mainnet');
  const node = open({ name: pin.name, genesis: { id: pin.id, bits: pin.bits, timeMs: pin.timeMs } });
  assert.equal(node.height, 0);
  assert.equal(node.ledger.tree.size, 0);
  assert.equal(node.network.genesisNote, null);
  assert.equal(node.network.genesisPay, null);
  const audit = await node.supplyAudit();
  assert.equal(audit.height, 0);
  assert.equal(audit.circulating, 0n);
  node.close();
});

test('a mainnet node refuses a genesis that is not the empty-ledger header of its time and bits', () => {
  const pin = pinnedGenesis('mainnet');
  const genesis = { id: pin.id, bits: pin.bits, timeMs: pin.timeMs };
  const base = { name: pin.name };
  assert.throws(() => open({ ...base, genesis: { ...genesis, id: Buffer.alloc(48, 9) } }), /qr_node_genesis/);
  assert.throws(() => open({ ...base, genesis: { ...genesis, timeMs: pin.timeMs + 1000n } }), /qr_node_genesis/);
  assert.throws(() => open({ ...base, genesis: { ...genesis, bits: QR_REGTEST.genesisBits } }), /qr_node_genesis/);
  assert.throws(() => open({ ...base, genesis: { ...genesis, id: pinnedGenesis('testnet').id } }), /qr_node_genesis/);
  // An opening note on mainnet is refused whatever it is.
  assert.throws(() => open({ ...base, genesis, genesisNote: Buffer.alloc(48, 7) }), /qr_node$/);
});
