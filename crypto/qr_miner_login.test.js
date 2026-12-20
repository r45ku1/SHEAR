// Miner login (whitepaper section 8): a miner connects to a pool using only a worker name. No
// wallet address, key or signature is sent at login, and blocks never record a miner by name:
// a block's credit names share commitments and amounts, nothing else.
import test from 'node:test';
import assert from 'node:assert/strict';
import { parseMinerLogin, WORKER_NAME_MAX } from './qr/miner_login.js';
import { QLedger } from './qr/ledger.js';
import { RESERVE_REGTEST } from './qr/reserve.js';
import { QR_REGTEST_BOOK as BOOK } from './qr/params.js';
import { walletKeys, honestShare, referenceVerifySpend, referenceProofBytes } from './qr/dev_kit.js';

test('a login is a worker name and nothing else', () => {
  assert.deepEqual(parseMinerLogin({ worker: 'rig-01' }), { ok: true, worker: 'rig-01' });
  assert.deepEqual(parseMinerLogin({ worker: 'A_b-9' }), { ok: true, worker: 'A_b-9' });
  assert.equal(WORKER_NAME_MAX, 32);
  assert.equal(parseMinerLogin({ worker: 'x'.repeat(32) }).ok, true);
});

test('attack: a login that carries an address, a key, a signature or any other field is refused', () => {
  const keys = walletKeys();
  const addr = keys.address(0).addr.toString('hex');
  for (const extra of [{ addr }, { dest: 'ssa1qqqq' }, { login: 'ssa1qqqq.rig' }, { pubkey: addr }, { sig: 'ab' }, { pass: 'x' }, { nk: keys.nk.toString('hex') }]) {
    assert.deepEqual(parseMinerLogin({ worker: 'rig-01', ...extra }), { ok: false, reason: 'login_extra_field' }, Object.keys(extra)[0]);
  }
  assert.deepEqual(parseMinerLogin({}), { ok: false, reason: 'login_worker' });
  assert.deepEqual(parseMinerLogin(null), { ok: false, reason: 'login_shape' });
  assert.deepEqual(parseMinerLogin('rig-01'), { ok: false, reason: 'login_shape' });
  assert.deepEqual(parseMinerLogin([{ worker: 'rig-01' }]), { ok: false, reason: 'login_shape' });
});

test('attack: a worker name cannot smuggle an address or a key', () => {
  const refused = (worker) => parseMinerLogin({ worker }).reason;
  assert.equal(refused(''), 'login_worker');
  assert.equal(refused('x'.repeat(33)), 'login_worker');
  assert.equal(refused(7), 'login_worker');
  assert.equal(refused('rig 01'), 'login_worker');
  assert.equal(refused('ssa1qqqq.rig'), 'login_worker', 'the old address.worker form');
  for (const name of ['ssa1qpzry9x8gf2tvdw0', 'she1qpzry9x8gf2tvdw0', 'shear1qpzry9x8gf2', 'SSA1QPZRY9X8', 'She1abc']) {
    assert.equal(refused(name), 'login_worker_is_address', name);
  }
  // 32 hex characters are 16 bytes of key material: not a name.
  assert.equal(refused('0123456789abcdef0123456789ABCDEF'), 'login_worker_is_key');
  assert.equal(parseMinerLogin({ worker: '0123456789abcdef' }).ok, true, 'a short hex name is a name');
});

test('attack: a block credit that records a miner name, an address or any other field is refused', () => {
  const ledger = new QLedger({ verifySpend: referenceVerifySpend, proofBytes: referenceProofBytes, book: BOOK, reserve: RESERVE_REGTEST });
  const keys = walletKeys();
  const { credit } = honestShare({ keys, amount: 500n });
  for (const extra of [{ worker: 'rig-01' }, { addr: keys.address(0).addr }, { finder: true }, { pool: 'p' }]) {
    assert.equal(ledger.applyBlock([], [{ ...credit, ...extra }]).reason, 'malformed:credit', Object.keys(extra)[0]);
  }
  assert.equal(ledger.claimTree.size, 0);
  assert.equal(ledger.applyBlock([], [credit]).ok, true);
});
