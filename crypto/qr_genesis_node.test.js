// A node that is given the genesis pay code starts from that allocation note, and only
// from the header that note commits to.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QR_NETWORKS, QR_REGTEST, QR_REGTEST_BOOK, withGenesis, genesisTimeMs } from './qr/params.js';
import { genesisHeader, headerId } from './qr/block.js';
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

function net(text) {
  return { ...withGenesis(QR_NETWORKS.testnet, DATE), genesisPay: text, genesisBits: QR_REGTEST.genesisBits };
}

function open(text, id) {
  const n = net(text);
  return new QNode({
    book: QR_REGTEST_BOOK,
    name: n.name,
    genesis: { id, bits: n.genesisBits, timeMs: genesisTimeMs(n) },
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
}

test('a node given the pay code starts with the allocation note and refuses another genesis id', () => {
  const text = pay();
  const id = headerId(genesisHeader(net(text)));
  const node = open(text, id);
  assert.equal(node.ledger.tree.size, 1);
  assert.ok(node.genesis.id.equals(id));
  assert.throws(() => open(text, Buffer.alloc(48)), /qr_node_genesis/);
});
