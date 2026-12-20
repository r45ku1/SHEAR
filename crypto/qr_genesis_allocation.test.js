// The genesis allocation. Testnet holds 144,000 SHE for its faucet, as one note sealed to
// the pay code the network is given. Mainnet holds none (order C-1123 item 8): no SHE exists
// there before the first block is mined. The body names no other transaction. A network
// with no pay code is still an empty ledger.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QR_NETWORKS, QR_REGTEST_BOOK, withGenesis, RHO_PER_SHE, SHE_ASSET } from './qr/params.js';
import { genesisHeader, genesisBook, genesisAllocation, bodyHolds, blockBody, NO_NEXT_ROOT, NO_SEAT_ROOT } from './qr/block.js';
import { encodePayCode } from './qr/pay_code.js';
import { deliveryKeys, openNote } from './qr/note_seal.js';
import { walletKeys } from './qr/tx_build.js';
import { noteCommit } from './qr/note.js';
import { NoteTree } from './qr/tree.js';
import { QLedger } from './qr/ledger.js';
import { RESERVE_REGTEST } from './qr/reserve.js';
import { referenceVerifySpend } from './qr/dev_kit.js';

const DATE = '2026-12-18T00:40:00Z';

function pay(seedByte) {
  const seed = Buffer.alloc(32, seedByte);
  const keys = walletKeys(seed);
  const { d, addr } = keys.address(0);
  const to = deliveryKeys(seed, 0);
  return { to, addr, d, text: encodePayCode({ addr, d, xPublic: to.xPublic, hqcPublic: to.hqcPublic }) };
}

function netWith(name, text) {
  return { ...withGenesis(QR_NETWORKS[name], DATE), genesisPay: text };
}

function after(note) {
  const tree = new NoteTree();
  tree.append(note.cm);
  const empty = new QLedger({ verifySpend: referenceVerifySpend, book: QR_REGTEST_BOOK, reserve: RESERVE_REGTEST }).state();
  return {
    ...empty,
    dagRoot: Buffer.alloc(48),
    coinbase: Buffer.alloc(48),
    nextRoot: NO_NEXT_ROOT,
    seatRoot: NO_SEAT_ROOT,
    noteRoot: tree.rootAt(),
  };
}

test('the testnet genesis block holds 144,000 SHE sealed to its pay code', () => {
  const p = pay(0x5a);
  const net = netWith('testnet', p.text);
  const note = genesisAllocation(net);
  assert.equal(note.value, 144_000n * RHO_PER_SHE);
  const opened = openNote(p.to, note.ct);
  assert.ok(opened, 'the pay code opens the allocation');
  assert.equal(opened.value, note.value);
  assert.ok(opened.d.equals(p.d));
  assert.ok(opened.r.equals(note.r));
  assert.ok(noteCommit({ value: note.value, asset: SHE_ASSET, addr: p.addr, rho: note.rho, r: note.r }).equals(note.cm));
  const header = genesisHeader(net);
  assert.deepEqual(bodyHolds(header, blockBody([]), after(note)), { ok: true, proofs: true, delivery: true });
  const again = genesisAllocation(net);
  assert.ok(again.ct.equals(note.ct) && again.cm.equals(note.cm), 'every node seals the same note');
});

test('mainnet has no genesis allocation: no SHE exists before the first block, with a pay code or without one', () => {
  const a = pay(0x5a);
  const b = pay(0x5b);
  const bare = withGenesis(QR_NETWORKS.mainnet, DATE);
  const empty = new QLedger({ verifySpend: referenceVerifySpend, book: QR_REGTEST_BOOK, reserve: RESERVE_REGTEST }).state();
  const state = { ...empty, dagRoot: Buffer.alloc(48), coinbase: Buffer.alloc(48), nextRoot: NO_NEXT_ROOT, seatRoot: NO_SEAT_ROOT };
  for (const net of [netWith('mainnet', a.text), netWith('mainnet', b.text), bare]) {
    assert.equal(genesisAllocation(net), null);
    // The genesis is that of an empty ledger, and one book whatever pay code is given.
    assert.ok(genesisHeader(net).equals(genesisHeader(bare)));
    assert.ok(genesisBook(net).equals(genesisBook(bare)));
    assert.deepEqual(bodyHolds(genesisHeader(net), blockBody([]), state), { ok: true, proofs: true, delivery: true });
  }
  // Text that is no pay code is still refused, not passed over.
  assert.throws(() => genesisAllocation(netWith('mainnet', 'not a pay code')));
  // The testnet's faucet allocation stands, and another pay code there is another book.
  assert.equal(genesisAllocation(netWith('testnet', a.text)).value, 144_000n * RHO_PER_SHE);
  assert.ok(!genesisBook(netWith('testnet', a.text)).equals(genesisBook(netWith('testnet', b.text))));
});

test('a genesis date with no pay code still has an empty ledger', () => {
  const net = withGenesis(QR_NETWORKS.testnet, DATE);
  assert.equal(genesisAllocation(net), null);
  const header = genesisHeader(net);
  const empty = new QLedger({ verifySpend: referenceVerifySpend, book: QR_REGTEST_BOOK, reserve: RESERVE_REGTEST }).state();
  const state = { ...empty, dagRoot: Buffer.alloc(48), coinbase: Buffer.alloc(48), nextRoot: NO_NEXT_ROOT, seatRoot: NO_SEAT_ROOT };
  assert.deepEqual(bodyHolds(header, blockBody([]), state), { ok: true, proofs: true, delivery: true });
});
