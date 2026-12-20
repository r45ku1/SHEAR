// The public supply figures count the genesis allocation. A node given the pay code
// reports that sum at height 0, before any block is mined.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QR_NETWORKS, QR_REGTEST, QR_REGTEST_BOOK, withGenesis, genesisTimeMs } from './qr/params.js';
import { genesisHeader, headerId, genesisAllocation } from './qr/block.js';
import { QNode } from './qr/node.js';
import { RESERVE_REGTEST } from './qr/reserve.js';
import { encodePayCode } from './qr/pay_code.js';
import { deliveryKeys } from './qr/note_seal.js';
import { walletKeys } from './qr/tx_build.js';
import {
  referenceVerifySpend, referenceVerifyLock, referenceVerifyBatch, referenceVerifyClaim, referenceVerifyReserve,
  referenceProofBytes, referenceProofWire, referenceProofFromWire, devShareHash,
} from './qr/dev_kit.js';

const DATE = '2026-12-18T00:40:00Z';

function pay() {
  const seed = Buffer.alloc(32, 0x5a);
  const keys = walletKeys(seed);
  const { d, addr } = keys.address(0);
  const to = deliveryKeys(seed, 0);
  return encodePayCode({ addr, d, xPublic: to.xPublic, hqcPublic: to.hqcPublic });
}

test('a node given the pay code counts the allocation in circulating supply', async () => {
  const text = pay();
  const n = { ...withGenesis(QR_NETWORKS.testnet, DATE), genesisPay: text, genesisBits: QR_REGTEST.genesisBits };
  const node = new QNode({
    book: QR_REGTEST_BOOK,
    name: n.name,
    genesis: { id: headerId(genesisHeader(n)), bits: n.genesisBits, timeMs: genesisTimeMs(n) },
    genesisPay: text,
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
  });
  const audit = await node.supplyAudit();
  assert.equal(audit.height, 0);
  assert.equal(audit.circulating, genesisAllocation(n).value);
});

test('a mainnet node given a pay code opens on an empty ledger and counts no SHE at height 0', async () => {
  const text = pay();
  const n = { ...withGenesis(QR_NETWORKS.mainnet, DATE), genesisPay: text, genesisBits: QR_REGTEST.genesisBits };
  assert.equal(genesisAllocation(n), null);
  const node = new QNode({
    book: QR_REGTEST_BOOK,
    name: n.name,
    genesis: { id: headerId(genesisHeader(n)), bits: n.genesisBits, timeMs: genesisTimeMs(n) },
    genesisPay: text,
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
  });
  assert.equal(node.ledger.tree.size, 0);
  const audit = await node.supplyAudit();
  assert.equal(audit.height, 0);
  assert.equal(audit.circulating, 0n);
});
