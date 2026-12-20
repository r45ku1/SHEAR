// One regtest node as its own process (QR-DESIGN section 35): a QNode on its own DiskStore
// folder, its peer layer on a loopback port the system picks, a wallet and a miner. It is
// started and driven by regtest_net.js over the process channel, and by nothing else: it takes
// no network commands, and ends when its parent goes. Developer network only: its proofs are
// the reference ones (dev_kit.js) and its proof of work the developer hash.
//
// It never starts another process.
import { createHash } from 'node:crypto';

import { QPeers } from '../qr/peer.js';
import { DiskStore } from '../qr/store.js';
import { encodeState, decodeState } from '../qr/state_codec.js';
import { noteCommit, nullifier } from '../qr/note.js';
import { shareFloorTier } from '../qr/share_dag.js';
import { walletKeys, devNode, honestNodeMiner, honestQClaim, honestQTx, honestDagShare } from '../qr/dev_kit.js';

if (typeof process.send !== 'function') {
  process.stderr.write('regtest_node_proc: started without a parent channel\n');
  process.exit(2);
}

const hex = (b) => b.toString('hex');
const pack = (v) => hex(encodeState(v));
const unpack = (h) => decodeState(Buffer.from(h, 'hex'));
// The developer chain runs on the wall clock, from a genesis far enough in the past that
// blocks 90 seconds apart stay behind it.
const clock = { get ms() { return BigInt(Date.now()); } };

let node = null;
let peers = null;
let miner = null;
let keys = null;
const events = [];

// Where a note sits in the node's tree, or -1: the wallet looks its own notes up by commitment.
function leafOf(tree, cm) {
  const leaves = tree.done[0];
  for (let i = leaves.length - 1; i >= 0; i--) if (leaves[i].equals(cm)) return i;
  return -1;
}
// What a send could use now, of the wallet's notes: on this node's chain, under its newest
// anchor, and not spent. Counted from the node's own ledger and nothing else.
function usable(notes, wallet = keys) {
  const { ledger } = node;
  const anchored = (ledger.newestAnchor() ?? { size: 0 }).size;
  const out = [];
  for (const note of notes) {
    const index = leafOf(ledger.tree, noteCommit(note));
    if (index < 0 || index >= anchored) continue;
    if (ledger.spent.has(hex(nullifier(wallet.nk, note.rho)))) continue;
    out.push({ keys: wallet, note, index });
  }
  return out;
}

const commands = {
  // { dir, seed, genesisTimeMs, limits, random }: open the store folder and listen.
  async start({ dir, seed, genesisTimeMs, limits = {}, random = null }) {
    if (node) throw new Error('started');
    keys = walletKeys(Buffer.from(seed, 'hex'));
    node = devNode({ genesisTimeMs: BigInt(genesisTimeMs), clock, store: new DiskStore({ dir }) }).node;
    peers = new QPeers({
      node,
      // (A developer network on one machine: its nodes are one address group, and each
      // is a group of its own for the way a stem goes. C-892.)
      limits,
      ownMachineGroups: true,
      ...(random === null ? {} : { random: () => random }),
      onEvent: (e) => events.push({ ...e, at: Date.now() }),
    });
    miner = honestNodeMiner({ node, keys, accept: (block) => peers.acceptBlock(block) });
    const port = await peers.listen();
    return { port, pid: process.pid, height: node.height };
  },
  status() {
    return {
      height: node.height,
      storeHeight: node.store.height(),
      prunedTo: node.store.prunedTo(),
      tip: hex(node.tip.id),
      work: node.work.toString(),
      state: hex(createHash('sha384').update(encodeState(node.dumpState())).digest()),
      halted: node.halted,
      peers: peers.list().map((p) => p.key).sort(),
      mempool: node.mempool.entries.length,
      shares: node.shares.size,
      stem: peers.stem.size,
      stats: { ...peers.stats },
    };
  },
  events({ type = null } = {}) {
    return events.filter((e) => type === null || e.type === type);
  },
  connect: ({ port }) => peers.connect('127.0.0.1', port),
  disconnect({ key }) {
    peers.disconnect(key);
    return true;
  },
  // Mine `count` blocks with this node's wallet as the miner, each on the node's tip.
  mine({ count = 1 } = {}) {
    for (let i = 0; i < count; i++) miner.mine({ pool: true, limit: node.ledger.blockBytesLimit() });
    return { height: node.height, tip: hex(node.tip.id) };
  },
  // Mine until the wallet holds `count` new notes a send can use. Returns the notes.
  fund({ count }) {
    while (miner.credits.length < count) miner.mine({ pool: true });
    miner.settle();
    const { d, addr } = keys.address(0);
    const claims = miner.credits.splice(0, count).map((share) => honestQClaim({ ledger: node.ledger, shares: [share], addr, fee: 1n }));
    for (const c of claims) {
      const r = node.submitTx(c.tx);
      if (!r.ok) throw new Error(`claim:${r.reason}`);
    }
    miner.mine({ pool: true, limit: node.ledger.blockBytesLimit() });
    miner.settle();
    return claims.map((c) => pack({ ...c.note, d }));
  },
  // Send 1,000 from one of the wallet's notes to `to` (an address), the rest back to the
  // wallet. The transaction goes to the node's peer layer, as a wallet's does: on the stem.
  // Returns the two notes it makes.
  spend({ note, to, fee = '100' }) {
    const [coin] = usable([unpack(note)]);
    if (!coin) return { ok: false, reason: 'not_spendable' };
    const back = keys.address(2);
    const built = honestQTx({ ledger: node.ledger, inputs: [coin], fee: BigInt(fee), outputs: [{ addr: Buffer.from(to, 'hex'), value: 1_000n }, { addr: back.addr, value: coin.note.value - 1_000n - BigInt(fee) }] });
    const r = peers.submitTx(built.tx);
    if (!r.ok) return r;
    return { ok: true, paid: pack(built.notes[0]), change: pack({ ...built.notes[1], d: back.d }) };
  },
  address: ({ index = 1 } = {}) => hex(keys.address(index).addr),
  // A share of this node's own miner, on the stem.
  share() {
    const timeMs = node.tip.timeMs + 60_000n;
    const made = node.candidate({ timeMs, seats: [] });
    if (!made.ok) throw new Error(`candidate:${made.reason}`);
    const share = honestDagShare({ dag: node.dag, keys, tier: shareFloorTier(made.bits), template: made.template, timeMs });
    return { ...peers.submitShare(share.wire), id: hex(share.id) };
  },
  // Spendable: the sum, in integer units, of a wallet's notes a send could use on this node.
  // seed: the wallet (this node's own unless given).
  spendable({ notes, seed = null }) {
    const wallet = seed === null ? keys : walletKeys(Buffer.from(seed, 'hex'));
    return usable(notes.map(unpack), wallet).reduce((sum, c) => sum + c.note.value, 0n).toString();
  },
  prune: () => node.pruneProofs(),
  async stop() {
    await peers.close();
    node.close();
    setImmediate(() => process.exit(0));
    return true;
  },
};

process.on('message', async ({ id, cmd, args }) => {
  try {
    if (!Object.hasOwn(commands, cmd)) throw new Error(`unknown:${cmd}`);
    if (!node && cmd !== 'start') throw new Error('not_started');
    process.send({ id, ok: true, result: await commands[cmd](args ?? {}) });
  } catch (e) {
    process.send({ id, ok: false, error: String(e?.message ?? e) });
  }
});
// The parent went: so does this node. Nothing is left running behind a test.
process.on('disconnect', () => process.exit(0));
