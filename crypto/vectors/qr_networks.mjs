// Shared vector: the networks a wallet joins. For each, its name, the port of its nodes' wallet
// service and the day-0 bits; the developer network's book and genesis id (its genesis time is
// picked when a chain is started); and book ids for a few names and genesis hashes. The public
// testnet's pinned genesis (its header id, time, note commitment and book: the node's pin, which
// the wallet's own pin is held to), and mainnet's: its header id, time and book, with no note,
// because mainnet opens with an empty ledger.
// Checked by crypto/qr_networks_vectors.test.js and wallet/test/qr_networks_test.dart.
// Run it to write the file again after a change: node crypto/vectors/qr_networks.mjs
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { H } from '../qr/suite.js';
import { bookId, pinnedGenesis, QR_NETWORKS, QR_REGTEST, QR_REGTEST_BOOK } from '../qr/params.js';
import { NETWORKS } from '../../sentinel/src/config.js';

const hex = (b) => Buffer.from(b).toString('hex');

export function qrNetworksVectors() {
  const pin = pinnedGenesis('testnet');
  const main = pinnedGenesis('mainnet');
  return {
    about: 'The networks a wallet joins: made by crypto/vectors/qr_networks.mjs from crypto/qr/params.js and sentinel/src/config.js, checked by crypto/qr_networks_vectors.test.js and wallet/test/qr_networks_test.dart.',
    regtest: {
      name: QR_REGTEST.name,
      book: hex(QR_REGTEST_BOOK),
      genesisId: hex(QR_REGTEST.genesisId),
      genesisBits: QR_REGTEST.genesisBits,
      walletPort: NETWORKS.regtest.walletPort,
    },
    testnet: {
      name: QR_NETWORKS.testnet.name,
      genesisBits: QR_NETWORKS.testnet.genesisBits,
      walletPort: NETWORKS.testnet.walletPort,
      // A time is a decimal string: JSON has no 64-bit integer.
      genesisId: hex(pin.id),
      genesisTimeMs: pin.timeMs.toString(),
      genesisNote: hex(pin.note),
      book: hex(pin.book),
    },
    mainnet: {
      name: QR_NETWORKS.mainnet.name,
      genesisBits: QR_NETWORKS.mainnet.genesisBits,
      walletPort: NETWORKS.mainnet.walletPort,
      genesisId: hex(main.id),
      genesisTimeMs: main.timeMs.toString(),
      book: hex(main.book),
    },
    books: [
      ['a', hex(H('emptyLeaf'))],
      ['shear-testnet-q1', hex(Buffer.alloc(48, 0x5a))],
      ['x'.repeat(64), hex(Buffer.alloc(48, 0xff))],
    ].map(([name, genesis]) => ({ name, genesis, book: hex(bookId(name, Buffer.from(genesis, 'hex'))) })),
  };
}

export const VECTOR_FILE = path.join(path.dirname(fileURLToPath(import.meta.url)), 'qr_networks.json');

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  fs.writeFileSync(VECTOR_FILE, `${JSON.stringify(qrNetworksVectors(), null, 1)}\n`);
  console.log(`wrote ${path.relative(process.cwd(), VECTOR_FILE)}`);
}
