// The live testnet takes its start time and its pay code from the operator, not from git.
// The pay code is read from a file. A printed config never contains that code.
import test from 'node:test';
import assert from 'node:assert/strict';

import { sentinelConfig, configText, SentinelConfigError, USAGE } from '../src/config.js';
import { networkOf } from '../src/sentinel.js';
import { QR_NETWORKS, withGenesis } from '../../crypto/qr/params.js';
import { genesisHeader, headerId } from '../../crypto/qr/block.js';
import { encodePayCode } from '../../crypto/qr/pay_code.js';
import { deliveryKeys } from '../../crypto/qr/note_seal.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';

const DATE = '2026-12-18T00:40:00Z';
const at = { platform: 'linux', env: {}, home: '/home/user' };
const cfg = (argv, more = {}) => sentinelConfig(argv, { ...at, ...more });
const refused = (argv, text, more) => assert.throws(() => cfg(argv, more), (e) => e instanceof SentinelConfigError && text.test(e.message), argv.join(' '));

function pay() {
  const seed = Buffer.alloc(32, 0x5a);
  const keys = walletKeys(seed);
  const { d, addr } = keys.address(0);
  const to = deliveryKeys(seed, 0);
  return encodePayCode({ addr, d, xPublic: to.xPublic, hqcPublic: to.hqcPublic });
}

test('a testnet config with no pay file leaves the pay code unset', () => {
  const c = cfg(['--network', 'testnet']);
  assert.equal(c.genesis, null);
  assert.equal(c.genesisPay, null);
});

test('testnet takes its start time and pay code from a file, and the printout never shows the code', () => {
  const text = pay();
  const readFile = (p) => {
    assert.equal(p, 'pay.txt');
    return `${text}\n`;
  };
  const c = cfg(['--network', 'testnet', '--genesis', DATE, '--genesis-pay-file', 'pay.txt'], { readFile });
  assert.equal(c.genesis, DATE);
  assert.equal(c.genesisPay, text);
  const shown = configText(c);
  assert.equal(shown.includes(text), false);
  assert.equal(shown.includes(text.slice(0, 40)), false);
  assert.equal(Object.hasOwn(JSON.parse(shown), 'genesisPay'), false);
  assert.equal(JSON.parse(shown).genesis, DATE);
  const spec = { ...withGenesis(QR_NETWORKS.testnet, DATE), genesisPay: text };
  const opened = networkOf(c);
  assert.ok(opened.genesis.id.equals(headerId(genesisHeader(spec))));
  assert.match(USAGE, /--genesis-pay-file/);
});

test('a pay code file is for testnet only, and testnet needs both the time and the file', () => {
  const readFile = () => 'no';
  refused(['--network', 'mainnet', '--genesis', DATE, '--genesis-pay-file', 'pay.txt'], /testnet network only/, { readFile });
  refused(['--network', 'regtest', '--regtest-genesis', DATE, '--genesis', DATE, '--genesis-pay-file', 'pay.txt'], /testnet network only/, { readFile });
  // With no network named a node is a mainnet node, which takes no start of its own.
  refused(['--genesis', DATE, '--genesis-pay-file', 'pay.txt'], /testnet network only/, { readFile });
  refused(['--network', 'testnet', '--genesis', DATE], /needs --genesis-pay-file/);
  refused(['--network', 'testnet', '--genesis-pay-file', 'pay.txt'], /needs --genesis/, { readFile });
  refused(['--network', 'testnet', '--genesis', DATE, '--genesis-pay-file', 'missing.txt'], /cannot read/, { readFile: () => { throw new Error('ENOENT'); } });
  refused(['--config', 'node.json'], /unknown key "genesisPay"/, { readFile: () => '{"genesisPay":"no"}' });
});
