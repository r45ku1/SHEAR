// Shared vector: what a wallet says to a Sentinel node's wallet service and what the node answers
// (sentinel/src/wallet_service.js; R158, R161). Made from the service's own parser and answers
// (walletRequest, walletAnswer) on a regtest chain of 40 blocks: every request as the node takes
// it, the exact frames it answers with, and requests it hangs up on. Checked by
// crypto/qr_wallet_service_vectors.test.js and wallet/test/qr_wallet_client_test.dart, which must
// write the same request bytes and read the same answers.
// Run it to write the file again after a change: node crypto/vectors/qr_wallet_service.mjs
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { devNode, honestNodeMiner, walletKeys } from '../qr/dev_kit.js';
import { wireEncode } from '../qr/wire.js';
import { walletRequest, walletAnswer, WALLET_MSG as W, WALLET_RANGE } from '../../sentinel/src/wallet_service.js';

const hex = (b) => Buffer.from(b).toString('hex');
const run = (n, seed) => Buffer.from(Array.from({ length: n }, (_, i) => (seed + 13 * i) & 0xff));
const LENGTH = 40;

export function qrWalletServiceVectors() {
  const { node, clock } = devNode();
  const miner = honestNodeMiner({ node, keys: walletKeys(run(32, 0x45)), clock });
  while (node.height < LENGTH) miner.mine();

  const asks = [
    ['hello', { t: W.hello, v: 1 }],
    ['headers of the first range', { t: W.getHeaders, from: 1 }],
    ['headers of the second range', { t: W.getHeaders, from: 17 }],
    ['headers of the range at the tip', { t: W.getHeaders, from: 33 }],
    ['headers past the tip', { t: W.getHeaders, from: 49 }],
    ['scan of the first range', { t: W.getScan, from: 1 }],
    ['scan of the second range', { t: W.getScan, from: 17 }],
    ['scan of the range at the tip', { t: W.getScan, from: 33 }],
    ['scan past the tip', { t: W.getScan, from: 49 }],
  ];
  const exchanges = asks.map(([name, msg]) => {
    const request = wireEncode(msg);
    const taken = walletRequest(request);
    if (!taken) throw new Error(`qr_wallet_service_vector_request:${name}`);
    return { name, request: hex(request), answers: [...walletAnswer(node, taken)].map(hex) };
  });

  const refused = [
    ['a range that does not start at 1 + 16k', wireEncode({ t: W.getScan, from: 2 })],
    ['a range from 0', wireEncode({ t: W.getHeaders, from: 0 })],
    ['a height as a whole number past 2^53', wireEncode({ t: W.getHeaders, from: 2n ** 60n + 1n })],
    ['a key too many', wireEncode({ t: W.getScan, from: 1, x: 1 })],
    ['another hello version', wireEncode({ t: W.hello, v: 2 })],
    ['an answer kind sent as a request', wireEncode({ t: W.status, height: 1, range: WALLET_RANGE })],
    ['an unknown kind', wireEncode({ t: 9, from: 1 })],
    ['a list, not a record', wireEncode([W.hello, 1])],
    ['bytes that are not a wire value', Buffer.from('68656c6c6f', 'hex')],
    ['a request longer than 256 bytes', wireEncode({ t: W.hello, v: 1, x: Buffer.alloc(300) })],
  ].map(([name, request]) => {
    if (walletRequest(request) !== null) throw new Error(`qr_wallet_service_vector_refused:${name}`);
    return { name, request: hex(request) };
  });

  return {
    genesisTimeMs: String(node.network.genesis.timeMs),
    about: 'A wallet and a Sentinel node wallet service (R158, R161): made by crypto/vectors/qr_wallet_service.mjs from sentinel/src/wallet_service.js, checked by crypto/qr_wallet_service_vectors.test.js and wallet/test/qr_wallet_client_test.dart. Work hash: SHA-256 of the header (devShareHash).',
    msg: W,
    range: WALLET_RANGE,
    genesis: { id: hex(node.genesis.id), height: 0, bits: node.genesis.bits, timeMs: String(node.genesis.timeMs) },
    nowMs: String(clock.ms),
    headers: node.headers(1, LENGTH).map(hex),
    exchanges,
    refused,
  };
}

export const VECTOR_FILE = path.join(path.dirname(fileURLToPath(import.meta.url)), 'qr_wallet_service.json');

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  fs.writeFileSync(VECTOR_FILE, `${JSON.stringify(qrWalletServiceVectors(), null, 1)}\n`);
  console.log(`wrote ${path.relative(process.cwd(), VECTOR_FILE)}`);
}
