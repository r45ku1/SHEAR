// The genesis date is a network config value with a placeholder, never a date in the code
// (STOP-POINT-1 gap 15: the design notes said Q2 2027, the v12 specs pin another date). A
// network whose date is not set has no genesis header and no book: nothing reads the placeholder
// as a time, and never as 0. Setting the date gives the genesis header, and the book id every
// transaction digest carries follows from that header.
import test from 'node:test';
import assert from 'node:assert/strict';
import { QLedger } from './qr/ledger.js';
import { RESERVE_REGTEST } from './qr/reserve.js';
import { QR_NETWORKS, QR_REGTEST_BOOK, GENESIS_UNSET, withGenesis, genesisTimeMs } from './qr/params.js';
import { genesisHeader, genesisBook, decodeHeader, bodyHolds, blockBody, NO_NEXT_ROOT, NO_SEAT_ROOT } from './qr/block.js';
import { referenceVerifySpend } from './qr/dev_kit.js';

test('testnet and mainnet are listed with the genesis date not set', () => {
  assert.deepEqual(Object.keys(QR_NETWORKS), ['testnet', 'mainnet']);
  for (const net of Object.values(QR_NETWORKS)) {
    assert.equal(net.genesis, GENESIS_UNSET);
    assert.throws(() => genesisTimeMs(net), /qr_genesis_unset/);
    assert.throws(() => genesisHeader(net), /qr_genesis_unset/);
    assert.throws(() => genesisBook(net), /qr_genesis_unset/);
  }
  // The names are ruled (C-831 card C); a book id carries the name, so a change is a new network.
  assert.deepEqual([QR_NETWORKS.testnet.name, QR_NETWORKS.mainnet.name], ['shear-testnet-q1', 'shear-mainnet-q1']);
  assert.equal(Object.isFrozen(QR_NETWORKS) && Object.isFrozen(QR_NETWORKS.mainnet), true);
});

test('setting the date gives the genesis header and the book', () => {
  const net = withGenesis(QR_NETWORKS.testnet, '2027-03-01T14:00:00Z');
  assert.equal(QR_NETWORKS.testnet.genesis, GENESIS_UNSET, 'the listed network is not changed');
  assert.equal(genesisTimeMs(net), 1_803_909_600_000n);
  const header = genesisHeader(net);
  const h = decodeHeader(header);
  assert.equal(h.timeMs, 1_803_909_600_000n);
  assert.ok(h.prev.equals(Buffer.alloc(48)), 'no block before genesis');
  assert.equal(h.bits, net.genesisBits);
  assert.equal(h.nonce, 0n);
  // The genesis body is empty and the ledger is empty.
  const empty = new QLedger({ verifySpend: referenceVerifySpend, book: QR_REGTEST_BOOK, reserve: RESERVE_REGTEST }).state();
  // Genesis names no transaction for block 1 (R163).
  // Genesis seats no share for block 1 either (R163, SY-15 A).
  const state = { ...empty, dagRoot: Buffer.alloc(48), coinbase: Buffer.alloc(48), nextRoot: NO_NEXT_ROOT, seatRoot: NO_SEAT_ROOT };
  assert.deepEqual(bodyHolds(header, blockBody([]), state), { ok: true, proofs: true, delivery: true });
  // The book follows from the network name and the genesis header: another date, another book.
  const book = genesisBook(net);
  assert.equal(book.length, 48);
  assert.ok(book.equals(genesisBook(withGenesis(QR_NETWORKS.testnet, '2027-03-01T14:00:00Z'))));
  assert.ok(!book.equals(genesisBook(withGenesis(QR_NETWORKS.testnet, '2027-03-01T14:00:01Z'))));
  assert.ok(!book.equals(genesisBook(withGenesis(QR_NETWORKS.mainnet, '2027-03-01T14:00:00Z'))));
});

test('attack: a date that is not a whole UTC second in the form YYYY-MM-DDTHH:MM:SSZ is refused, and nothing reads as 0', () => {
  const bad = ['', '2027-03-01', '2027-03-01T14:00:00', '2027-03-01T14:00:00+01:00', '2027-03-01T14:00:00.500Z', '2027-02-30T00:00:00Z',
    '1970-01-01T00:00:00Z', '2026-12-11T23:59:59Z', 0, 1_803_909_600_000, null, undefined, GENESIS_UNSET];
  for (const date of bad) assert.throws(() => withGenesis(QR_NETWORKS.mainnet, date), /qr_genesis_date/, String(date));
  // A config made by hand with a 0 or a number where the date belongs is refused when read.
  for (const genesis of [0, 0n, '0', 1_803_909_600_000, '']) {
    assert.throws(() => genesisTimeMs({ ...QR_NETWORKS.mainnet, genesis }), /qr_genesis_(date|unset)/, String(genesis));
  }
  assert.throws(() => genesisTimeMs({ ...QR_NETWORKS.mainnet, genesis: undefined }), /qr_genesis_unset/);
});
