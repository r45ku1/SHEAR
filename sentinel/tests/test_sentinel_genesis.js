// Testnet opens on its pinned genesis when no start is given (Owner GO, card G; C-1165), and on
// the genesis header of a pay code when one is. Mainnet opens on its own pinned genesis (Owner
// ruling D1; in full in test_sentinel_mainnet.js). The pruned-work floor is the work of 1,001
// headers at the genesis bits (the prune depth plus the block itself).
import test from 'node:test';
import assert from 'node:assert/strict';
import { networkOf } from '../src/sentinel.js';
import { QR_NETWORKS, withGenesis, pinnedGenesis } from '../../crypto/qr/params.js';
import { genesisHeader, headerId, PROOF_PRUNE_DEPTH } from '../../crypto/qr/block.js';
import { blockWork } from '../../crypto/qr/share_dag.js';
import { RESERVE_TESTNET } from '../../crypto/qr/reserve.js';
import { encodePayCode } from '../../crypto/qr/pay_code.js';
import { deliveryKeys } from '../../crypto/qr/note_seal.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';

const DATE = '2026-12-18T00:40:00Z';

function pay() {
  const seed = Buffer.alloc(32, 0x5a);
  const keys = walletKeys(seed);
  const { d, addr } = keys.address(0);
  const to = deliveryKeys(seed, 0);
  return encodePayCode({ addr, d, xPublic: to.xPublic, hqcPublic: to.hqcPublic });
}

test('testnet opens on the pinned genesis with no genesis date and no pay code', () => {
  const pin = pinnedGenesis('testnet');
  for (const config of [{ network: 'testnet', book: 'shear-testnet-q1' }, { network: 'testnet', book: 'shear-testnet-q1', genesis: null, genesisPay: null }]) {
    const opened = networkOf(config);
    assert.equal(opened.name, 'shear-testnet-q1');
    assert.ok(opened.genesis.id.equals(pin.id));
    assert.equal(opened.genesis.bits, QR_NETWORKS.testnet.genesisBits);
    assert.equal(opened.genesis.timeMs, pin.timeMs);
    assert.ok(opened.book.equals(pin.book));
    assert.ok(opened.genesisNote.equals(pin.note));
    assert.equal(opened.genesisPay ?? null, null);
    assert.equal(opened.minPrunedWork, BigInt(PROOF_PRUNE_DEPTH + 1) * blockWork(QR_NETWORKS.testnet.genesisBits));
    assert.equal(opened.reserve, RESERVE_TESTNET);
  }
});

test('mainnet opens on its own pin, another chain than the testnet, with no opening note', () => {
  const opened = networkOf({ network: 'mainnet', book: 'shear-mainnet-q1' });
  assert.equal(opened.name, 'shear-mainnet-q1');
  assert.ok(opened.genesis.id.equals(pinnedGenesis('mainnet').id));
  assert.ok(!opened.genesis.id.equals(pinnedGenesis('testnet').id));
  assert.equal(opened.genesisNote ?? null, null);
});

test('testnet opens on the allocation header when the date and pay code are set', () => {
  const text = pay();
  const spec = { ...withGenesis(QR_NETWORKS.testnet, DATE), genesisPay: text };
  const opened = networkOf({ network: 'testnet', book: 'shear-testnet-q1', genesis: DATE, genesisPay: text });
  assert.ok(opened.genesis.id.equals(headerId(genesisHeader(spec))));
  assert.equal(opened.genesis.bits, spec.genesisBits);
  assert.equal(opened.minPrunedWork, BigInt(PROOF_PRUNE_DEPTH + 1) * blockWork(spec.genesisBits));
  assert.equal(opened.reserve, RESERVE_TESTNET);
  assert.equal(opened.name, 'shear-testnet-q1');
  assert.equal(opened.genesisNote ?? null, null);
});
