// The node end of the live leg of wallet/test/qr_incoming_waiting_test.dart (Owner order C-1275):
// a developer node whose open mempool holds a payment sealed to the pay code given on the command
// line, behind its wallet port (sentinel/src/wallet_service.js) on loopback, port chosen by the
// system. Started by the test with the pinned Node runtime (SHEAR_LINK_NODE).
//   node wallet_waiting_node.mjs <pay code> [value in units] [memo]
// It writes one JSON line when it listens ({ ready, port, tip, digest, cm, value }); on a line
// "mine" on its standard input it mines what its mempool holds and writes { mined, tip }. It ends
// when its standard input closes, or after two minutes, so it never outlives the test.
import assert from 'node:assert/strict';
import { createInterface } from 'node:readline';
import { QR_REGTEST_BOOK } from '../../crypto/qr/params.js';
import { blockBody, itemDigest } from '../../crypto/qr/block.js';
import { decodePayCode } from '../../crypto/qr/pay_code.js';
import { walletKeys, devNode, honestNodeMiner, honestQClaim, honestQTx } from '../../crypto/qr/dev_kit.js';
import { walletService } from '../src/wallet_service.js';

const say = (o) => process.stdout.write(`${JSON.stringify(o)}\n`);
const [payCode, valueText = '4242', memoText = ''] = process.argv.slice(2);
const to = decodePayCode(payCode);
const value = BigInt(valueText);

const a = devNode();
const { node } = a;
const alice = walletKeys();
const miner = honestNodeMiner({ node, keys: alice, clock: a.clock });
while (miner.credits.length < 9) miner.mine();
miner.settle();
const { d, addr } = alice.address(0);
const claim = honestQClaim({ ledger: node.ledger, shares: miner.credits.splice(0, 8), addr, fee: 1n });
assert.deepEqual(node.submitTx(claim.tx), { ok: true });
const claimed = miner.mineHeld({ limit: node.ledger.blockBytesLimit() });
miner.settle();
const coin = { keys: alice, note: { ...claim.note, d }, index: miner.placed(claimed, claim.tx).positions[0] };
// The payment: its first output sealed to the pay code (with the memo), Alice's change the second.
const pay = honestQTx({
  ledger: node.ledger,
  inputs: [coin],
  fee: 100n,
  outputs: [
    { addr: to.addr, value, to: { ...to, memo: Buffer.from(memoText, 'utf8') } },
    { addr: alice.address(2).addr, value: coin.note.value - value - 100n },
  ],
});
assert.deepEqual(node.submitTx(pay.tx), { ok: true });
// In the open for the longest telling wait: shown to every asker (crypto/qr/shown.js).
a.clock.ms += 15_000n;
const { core } = blockBody([pay.tx], node.proofWire).items[0];

const svc = walletService({ node, book: QR_REGTEST_BOOK, host: '127.0.0.1', port: 0 });
const port = await svc.listen();
say({ ready: true, port, tip: node.height, digest: itemDigest(pay.tx, QR_REGTEST_BOOK).toString('hex'), cm: core.subarray(4 + 3 * 48, 4 + 4 * 48).toString('hex'), value: value.toString() });

let ended = false;
const end = () => {
  if (ended) return;
  ended = true;
  svc.close().then(() => process.exit(0));
};
const lines = createInterface({ input: process.stdin });
lines.on('line', (line) => {
  if (line.trim() !== 'mine') return;
  const mined = miner.mineHeld({ limit: node.ledger.blockBytesLimit() });
  say({ mined: mined.txs.length, tip: node.height });
});
lines.on('close', end);
setTimeout(end, 120_000).unref();
