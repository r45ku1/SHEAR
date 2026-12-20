// The allocation note is in the ledger a node starts from, not only in the header.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QR_NETWORKS, QR_REGTEST_BOOK, withGenesis } from './qr/params.js';
import { genesisAllocation } from './qr/block.js';
import { encodePayCode } from './qr/pay_code.js';
import { deliveryKeys } from './qr/note_seal.js';
import { walletKeys } from './qr/tx_build.js';
import { NoteTree } from './qr/tree.js';
import { QLedger } from './qr/ledger.js';
import { RESERVE_REGTEST } from './qr/reserve.js';
import { referenceVerifySpend } from './qr/dev_kit.js';

function pay() {
  const seed = Buffer.alloc(32, 0x5a);
  const keys = walletKeys(seed);
  const { d, addr } = keys.address(0);
  const to = deliveryKeys(seed, 0);
  return encodePayCode({ addr, d, xPublic: to.xPublic, hqcPublic: to.hqcPublic });
}

function ledger(genesisNote) {
  return new QLedger({
    verifySpend: referenceVerifySpend,
    book: QR_REGTEST_BOOK,
    reserve: RESERVE_REGTEST,
    ...(genesisNote === undefined ? {} : { genesisNote }),
  });
}

test('a ledger given the genesis allocation starts with that one note', () => {
  const net = { ...withGenesis(QR_NETWORKS.testnet, '2026-12-18T00:40:00Z'), genesisPay: pay() };
  const note = genesisAllocation(net);
  const tree = new NoteTree();
  tree.append(note.cm);
  const opened = ledger(note.cm);
  assert.equal(opened.tree.size, 1);
  assert.ok(opened.state().noteRoot.equals(tree.rootAt()));
  assert.equal(ledger().tree.size, 0);
});
