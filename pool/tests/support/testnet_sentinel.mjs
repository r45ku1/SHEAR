// Test-only: a node of the public testnet book on a fixture genesis, with its peer layer
// listening on loopback, as the Sentinel node a testnet pool is given. It stays at genesis:
// a testnet block costs real ShearHash work. The proof verifier is the built binary.
import { existsSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { QNode } from '../../../crypto/qr/node.js';
import { QPeers } from '../../../crypto/qr/peer.js';
import { MemoryStore } from '../../../crypto/qr/store.js';
import { QR_NETWORKS, withGenesis, genesisTimeMs } from '../../../crypto/qr/params.js';
import { genesisHeader, headerId, genesisBook, PROOF_PRUNE_DEPTH } from '../../../crypto/qr/block.js';
import { blockWork } from '../../../crypto/qr/share_dag.js';
import { RESERVE_TESTNET } from '../../../crypto/qr/reserve.js';
import { biniusVerifiers } from '../../../crypto/qr/binius.js';
import { shearHashPow } from '../../../crypto/qr/pow.js';

const here = dirname(fileURLToPath(import.meta.url));

function verifierBin() {
  const exe = process.platform === 'win32' ? '.exe' : '';
  const places = [
    process.env.SHEAR_QR_VERIFIER || '',
    join(here, '..', '..', '..', 'crypto', 'native', 'qr', 'binius-spend', 'target', 'release', `shear-qr-binius-spend${exe}`),
  ];
  const bin = places.find((p) => p !== '' && existsSync(p));
  if (bin === undefined) throw new Error('verifier_missing');
  return bin;
}

export async function testnetSentinel(date, pay) {
  const net = { ...withGenesis(QR_NETWORKS.testnet, date), genesisPay: pay };
  const workDir = mkdtempSync(join(tmpdir(), 'shear-testnet-sentinel-'));
  const verifier = biniusVerifiers({ bin: verifierBin(), workDir });
  const node = new QNode({
    name: QR_NETWORKS.testnet.name,
    book: genesisBook(net),
    genesis: { id: headerId(genesisHeader(net)), bits: net.genesisBits, timeMs: genesisTimeMs(net) },
    genesisPay: pay,
    reserve: RESERVE_TESTNET,
    verifiers: verifier.verifiers,
    proofBytes: verifier.proofBytes,
    proofWire: verifier.proofWire,
    shareHash: shearHashPow,
    store: new MemoryStore(),
    minPrunedWork: BigInt(PROOF_PRUNE_DEPTH + 1) * blockWork(net.genesisBits),
  });
  const peers = new QPeers({ node });
  const port = await peers.listen();
  return {
    node,
    peers,
    port,
    sentinel: { host: '127.0.0.1', port },
    async close() {
      await peers.close();
      node.close();
      rmSync(workDir, { recursive: true, force: true });
    },
  };
}
