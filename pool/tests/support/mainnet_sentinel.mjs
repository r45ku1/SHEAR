// Test-only: a node of the mainnet book, with its peer layer listening on loopback, as the
// Sentinel node a mainnet pool is given. Its genesis is built here from the date and the
// network's day-0 bits with no opening note (0 SHE), not read from the pin, so a pool that
// opens the pinned genesis meets it only when the pin is that header. It stays at genesis.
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
import { RESERVE_MAINNET } from '../../../crypto/qr/reserve.js';
import { biniusVerifiers } from '../../../crypto/qr/binius.js';
import { shearHashPow } from '../../../crypto/qr/pow.js';

const here = dirname(fileURLToPath(import.meta.url));
export const MAINNET_DATE = '2026-12-21T00:00:00Z';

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

// The mainnet network as a node builds it: the date set, no pay code.
export function mainnetSpec() {
  return withGenesis(QR_NETWORKS.mainnet, MAINNET_DATE);
}

export async function mainnetSentinel() {
  const net = mainnetSpec();
  const workDir = mkdtempSync(join(tmpdir(), 'shear-mainnet-sentinel-'));
  const verifier = biniusVerifiers({ bin: verifierBin(), workDir });
  const node = new QNode({
    name: QR_NETWORKS.mainnet.name,
    book: genesisBook(net),
    genesis: { id: headerId(genesisHeader(net)), bits: net.genesisBits, timeMs: genesisTimeMs(net) },
    reserve: RESERVE_MAINNET,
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
